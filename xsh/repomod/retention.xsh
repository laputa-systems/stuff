##! Retain fleet guarantees for coverage, mutation, and strict profiles.

use actions_pins
use checkout_tree
use finding
use fleet.api
use fleet.intent
use workflow_make
use workflows

const policy_name = "fleet/policy/retention.toml"
const settings = [
  "rust.unsafe_code=forbid",
  "ty.missing-type-argument=error",
  "ty.unsound-return-statement=error",
  "ty.unused-ignore-comment=error",
  "ruff.ANN401=selected",
]

type Object = Map[Str, Any]

pure keys(value: Object) -> List[Str] { [row.key for row in value] |> sort |> collect() }

pure field(value: Object, key: Str) -> Any { value.get(key) ?? null }

## Read and validate the retention guarantees against the selected catalog.
export proc policy(catalog_file: Path) -> Result[Object, Error] {
  let file = catalog_file.parent() / "policy" / "retention.toml"
  fail "retention policy is a symlink" when file.is_symlink() ?? false
  let source = file.read_text() ?? { fail f"cannot load retention policy or catalog: {.message}" }
  let data = toml.decode(source) ?? { fail f"cannot load retention policy or catalog: {.message}" }
  let doc = data.require(Object)?
  let catalog = api.load_catalog(catalog_file) ?? { fail f"cannot load retention policy or catalog: {.message}" }
  let repos = intent.object_at(catalog, "repos")?
  var known = [
    f"{owner.key}/{repo.key}"
    for owner in repos
    for repo in owner.value.require(Object)?
  ]
  fail "unknown or missing retention guarantee, or invalid version" unless keys(doc) == [
    "coverage-target",
    "mutation-lane",
    "strict-profile",
    "version",
  ] and field(doc, "version") is 1
  for guarantee in ["mutation-lane", "coverage-target"] {
    guard let section = field(doc, guarantee).require(Object) else { fail f"invalid {guarantee} policy" }
    fail f"invalid {guarantee} policy" unless keys(section) == ["repositories"]
    guard let entries = field(section, "repositories").require(List[Any]) else { fail f"invalid {guarantee} policy" }
    for entry in entries {
      guard let name = entry.require(Str) else { fail f"{guarantee} names a repository outside the catalog" }
      fail f"{guarantee} names a repository outside the catalog" unless name in known
    }
  }

  guard let profiles = field(doc, "strict-profile").require(Object) else { fail "invalid strict-profile policy" }
  for entry in profiles {
    fail f"strict-profile names a repository outside the catalog: {entry.key}" unless entry.key in known
    guard let value = entry.value.require(Object) else { fail f"invalid strict-profile settings for {entry.key}" }
    fail f"invalid strict-profile settings for {entry.key}" unless keys(value) == ["settings"]
    guard let requested = field(value, "settings").require(List[Any]) else {
      fail f"invalid strict-profile settings for {entry.key}"
    }
    for item in requested {
      guard let setting = item.require(Str) else { fail f"unknown strict-profile setting for {entry.key}" }
      fail f"unknown strict-profile setting for {entry.key}" unless setting in settings
    }
  }

  Ok(doc)
}

## Check whether a root Makefile declares a retention target.
export proc targets(root: Path, repository: Str, id: Str, target: Str) -> Result[List[finding.Finding], Error] {
  let file = root / "Makefile"
  if file.kind()? == "symlink" {
    return Ok([finding.finding(repository, id, "Makefile", f"cannot determine {target} target", "operational")])
  }

  if file.kind()? != "file" {
    return Ok([finding.finding(repository, id, "Makefile", f"missing {target} target")])
  }

  let attempt = file.read_text()
  guard let source = attempt else { |problem|
    return Ok([finding.finding(repository, id, "Makefile", problem.message, "operational")])
  }
  guard let names = workflow_make.declared(source, include_phony: false) else {
    return Ok([finding.finding(repository, id, "Makefile", f"cannot determine {target} target", "operational")])
  }
  if target in names { Ok([]) } else { Ok([finding.finding(repository, id, "Makefile", f"missing {target} target")]) }
}

pure nested(data: Object, path: List[Str]) -> Any {
  var value: Any = data
  for key in path {
    guard let current = value.require(Object) else { return null }
    value = field(current, key)
  }

  value
}

pure rust_lint(data: Any, group: Str, name: Str, level: Str) -> Bool {
  guard let lints = data.require(Object) else { return false }
  let raw = nested(lints, [group, name])
  let actual = if let Ok(table) = raw.require(Object) { field(table, "level") } else { raw }
  (actual.require(Str) ?? "") == level
}

pure path_key(value: Path) -> Str { f"{value}".lower() }

proc manifest_paths(root: Path, directory: Path, depth: Int) -> Result[List[Path]] {
  let paths = collect {
    for file in checkout_tree.paths(root, directory)? {
      let name = file.name()
      if name == "Cargo.toml" and (file.kind()? == "file" or file.kind()? == "symlink") {
        yield file
      } else if depth < 4 and name not in [
        ".git",
        ".venv",
        ".work",
        "__pycache__",
        "dist",
        "fixtures",
        "generated",
        "node_modules",
        "target",
        "tests",
        "third_party",
        "vendor",
        "zig-pkg",
      ] and file.kind()? == "dir" {
        yield @manifest_paths(root, file, depth + 1)?
      }
    }
  }
  Ok(paths)
}

proc strict(root: Path, repository: Str, id: Str, requested: List[Str]) -> Result[List[finding.Finding]] {
  var rows = []
  for setting in requested {
    let halves = setting.split("=")
    let parts = halves[0].split(".")
    let group = parts[0]
    let lint = parts[1]
    let level = halves[1]
    let relative = if group == "rust" { "Cargo.toml" } else { "pyproject.toml" }
    let file = root / relative
    var data: Object = {}
    if file.kind(follow_symlinks: true)? != null {
      let text = file.read_text()
      if let Err(problem) = text {
        rows += [finding.finding(repository, id, relative, problem.message, "operational")]
        continue
      }

      let parsed = toml.decode(text?)
      if let Err(problem) = parsed {
        rows += [finding.finding(repository, id, relative, problem.message, "operational")]
        continue
      }

      data = parsed?.require(Object)?
    }

    if group == "rust" {
      if let Ok(workspace) = field(data, "workspace").require(Object) {
        let exclusions = field(workspace, "exclude").require(List[Any]) ?? []
        let excluded: List[Path] = collect {
          for item in exclusions {
            if let Ok(pattern) = item.require(Str) {
              if pattern != "" and ! pattern.starts_with("/") and ".." not in pattern.split("/") {
                yield @checkout_tree.matching(root, root, pattern)?
              }
            }
          }
        }
        var members = []
        let initial_count = rows.len()
        var manifests = manifest_paths(root, root, 0)?
        var explicit = []
        let raw_members = field(workspace, "members")
        if raw_members != null and ! (raw_members is List[Any]) {
          rows += [finding.finding(repository, id, "Cargo.toml", "workspace.members must be an array", "operational")]
        }

        if let Ok(items) = raw_members.require(List[Any]) {
          for item in items {
            if ! (item is Str) {
              rows += [
                finding.finding(
                  repository,
                  id,
                  "Cargo.toml",
                  "workspace.members contains a non-string path",
                  "operational",
                ),
              ]
            }
          }
        }

        if let Ok(patterns) = raw_members.require(List[Any]) {
          for item in patterns {
            if let Ok(pattern) = item.require(Str) {
              if ! pattern.starts_with("/") and ".." not in pattern.split("/") {
                explicit += checkout_tree.matching(root, root, f"{pattern}/Cargo.toml")?
              }
            }
          }
        }

        for manifest in explicit { if manifest not in manifests { manifests += [manifest] } }
        manifests = manifests |> sort-by(path_key) |> collect()
        var ignored = []
        if (root / ".git").kind(follow_symlinks: true)? != null {
          let result = run.capture --text --timeout=30s git -C $root ls-files -z --others --ignored --exclude-standard \
            --directory
          if result.status.ok {
            ignored = [
              if entry.ends_with("/") { entry[..entry.count_chars() - 1] } else { entry }
              for entry in result.stdout.split("\0")
              if entry != ""
            ]
          }
        }

        var nested_workspaces = []
        var offset = 0
        while offset < manifests.len() {
          let manifest = manifests[offset]
          offset += 1
          continue when manifest == root / "Cargo.toml" or manifest.kind()? == "symlink"
          let location = manifest.parent()
          continue when ! [path for path in excluded if location == path or f"{location}".starts_with(f"{path}/")].is_empty()
          let parsed = toml.decode(manifest.read_text() ?? "")
          if let Ok(value) = parsed {
            if let Ok(table) = value.require(Object) {
              if let Ok(child_workspace) = field(table, "workspace").require(Object) {
                nested_workspaces += [manifest.parent()]
                let child_members = field(child_workspace, "members")
                if child_members != null and ! (child_members is List[Any]) {
                  rows += [
                    finding.finding(
                      repository,
                      id,
                      f"{manifest.relative_to(root)}",
                      "workspace.members must be an array",
                      "operational",
                    ),
                  ]
                }

                if let Ok(patterns) = child_members.require(List[Any]) {
                  for item in patterns {
                    if let Ok(pattern) = item.require(Str) {
                      if ! pattern.starts_with("/") and ".." not in pattern.split("/") {
                        for child in checkout_tree.matching(root, manifest.parent(), f"{pattern}/Cargo.toml")? {
                          if child not in manifests { manifests += [child] }
                          if child not in explicit { explicit += [child] }
                        }
                      }
                    } else {
                      rows += [
                        finding.finding(
                          repository,
                          id,
                          f"{manifest.relative_to(root)}",
                          "workspace.members contains a non-string path",
                          "operational",
                        ),
                      ]
                    }
                  }
                }
              }
            }
          }
        }

        manifests = manifests |> sort-by(path_key) |> collect()
        for manifest in manifests {
          let parent = manifest.parent()
          let components = f"{manifest.relative_to(root)}".split("/")
          let name = f"{manifest.relative_to(root)}"
          let is_explicit = manifest in explicit
          let ignored_path = ! [entry for entry in ignored if name == entry or name.starts_with(f"{entry}/")].is_empty()
          continue when ! is_explicit and (components.len() > 6 or ignored_path or ! [part for part in components if part in [
            ".git",
            ".venv",
            ".work",
            "__pycache__",
            "dist",
            "fixtures",
            "generated",
            "node_modules",
            "target",
            "tests",
            "third_party",
            "vendor",
            "zig-pkg",
          ]].is_empty())
          continue when ! [part for part in components if part in [
            ".git",
            ".work",
            "node_modules",
            "vendor",
            "dist",
            ".venv",
            "target",
          ]].is_empty()
          continue when ! [path for path in excluded if parent == path or f"{parent}".starts_with(f"{path}/")].is_empty()
          if manifest.kind()? == "symlink" {
            rows += [
              finding.finding(
                repository,
                id,
                f"{manifest.relative_to(root)}",
                "Cargo manifest is a symlink and is not followed",
                "operational",
              ),
            ]
            continue
          }

          let source = manifest.read_text()
          if let Err(problem) = source {
            rows += [
              finding.finding(
                repository,
                id,
                f"{manifest.relative_to(root)}",
                f"Cargo manifest is unreadable: {problem.message}",
                "operational",
              ),
            ]
            continue
          }

          let parsed = toml.decode(source?)
          if let Err(problem) = parsed {
            rows += [
              finding.finding(
                repository,
                id,
                f"{manifest.relative_to(root)}",
                f"Cargo manifest is unreadable: {problem.message}",
                "operational",
              ),
            ]
            continue
          }

          let document = parsed?.require(Object)?
          continue when ! [path for path in nested_workspaces if parent == path or f"{parent}".starts_with(f"{path}/")].is_empty()
          continue unless field(document, "package") is Object
          members += [manifest]
          var lints = field(document, "lints")
          if let Ok(table) = lints.require(Object) {
            if field(table, "workspace") is true {
              lints = if table.len() == 1 { field(workspace, "lints") } else { null }
            }
          }

          if ! rust_lint(lints, group, lint, level) {
            rows += [
              finding.finding(repository, id, f"{manifest.relative_to(root)}", f"missing strict setting {setting}"),
            ]
          }
        }

        if members.is_empty() and rows.len() == initial_count {
          rows += [finding.finding(repository, id, "Cargo.toml", f"no workspace packages found for {setting}")]
        }

        continue
      }

      if ! rust_lint(field(data, "lints"), group, lint, level) {
        rows += [finding.finding(repository, id, relative, f"missing strict setting {setting}")]
      }
    } else if group == "ty" {
      if (nested(data, ["tool", "ty", "rules", lint]).require(Str) ?? "") != level {
        rows += [finding.finding(repository, id, relative, f"missing strict setting {setting}")]
      }
    } else {
      let select = nested(data, ["tool", "ruff", "lint", "select"]).require(List[Str]) ?? []
      let ignore = nested(data, ["tool", "ruff", "lint", "ignore"]).require(List[Str]) ?? []
      if ! ("ANN401" in select) or "ANN401" in ignore {
        rows += [finding.finding(repository, id, relative, f"missing strict setting {setting}")]
      }
    }
  }

  Ok(rows)
}

pure pr_trigger(document: Object, branch: Str?) -> Bool {
  let trigger = field(document, "on")
  if let Ok(value) = trigger.require(Str) { return value == "pull_request" }
  if let Ok(values) = trigger.require(List[Str]) { return "pull_request" in values }
  guard let events = trigger.require(Object) else { return false }
  return false unless "pull_request" in events
  let raw = field(events, "pull_request")
  return true when raw == null
  guard let options = raw.require(Object) else { return false }
  return false when ! [item.key for item in options if item.key in ["paths", "paths-ignore", "branches-ignore"]].is_empty()
  if "branches" in options {
    guard let branches = field(options, "branches").require(List[Str]) else { return false }
    return false when branch == null or branch not in branches
  }

  if "types" in options {
    let types = field(options, "types").require(List[Str]) ?? []
    return false when ! [name for name in ["opened", "synchronize", "reopened"] if name not in types].is_empty()
  }

  true
}

pure action_ok(step: Object, name: Str, relative: Str, pins: Map[Str, actions_pins.Pin], lock: Object) -> Bool {
  let spec = field(step, "uses").require(Str) ?? ""
  let parts = spec.split("@")
  return false unless parts.len() == 2 and parts[0].lower() == name
  guard let pin = pins.get(name) else { return false }
  let {sha, version, channel, ..} = pin
  return parts[1].lower() == sha.lower() when rx"^[a-fA-F0-9]{40}$".matches(parts[1])
  return false unless version != channel and rx"^v[0-9]+\.[0-9]+\.[0-9]+$".matches(version)
  let coverage = nested(lock, ["workflows", relative]).require(List[Str]) ?? []
  let lock_key = f"{parts[0].lower()}@{parts[1]}"
  return false unless lock_key in coverage
  let commit = nested(lock, ["dependencies", lock_key, "commit"]).require(Str) ?? ""
  commit.lower() == f"sha1-{sha.lower()}"
}

proc locked_mutmut(root: Path, repository: Str, id: Str) -> Result[List[finding.Finding]] {
  let message = "missing exact mutmut development pin in pyproject.toml and uv.lock"
  var documents: Map[Str, Object] = {}
  for relative in ["pyproject.toml", "uv.lock"] {
    let file = root / relative
    if file.kind(follow_symlinks: true)? == null { return Ok([finding.finding(repository, id, relative, message)]) }
    let text = file.read_text()
    if let Err(problem) = text {
      return Ok([finding.finding(repository, id, relative, problem.message, "operational")])
    }

    let parsed = toml.decode(text?)
    if let Err(problem) = parsed {
      return Ok([finding.finding(repository, id, relative, problem.message, "operational")])
    }

    documents = documents.set(relative, parsed?.require()?)
  }

  let raw_dev = nested(documents.get("pyproject.toml")?, ["dependency-groups", "dev"]).require(List[Any]) ?? []
  let raw_packages = field(documents.get("uv.lock")?, "package").require(List[Any]) ?? []
  let dev = collect {
    for item in raw_dev { if let Ok(value) = item.require(Str) { yield value } }
  }
  let versions = collect {
    for item in raw_packages {
      if let Ok(package) = item.require(Object) {
        if field(package, "name") is "mutmut" { yield field(package, "version").require(Str) ?? "" }
      }
    }
  }
  if versions.len() == 1 and rx"^[0-9]+\.[0-9]+\.[0-9]+$".matches(versions[0]) and f"mutmut=={versions[0]}" in dev {
    return Ok([])
  }

  Ok([finding.finding(repository, id, "uv.lock", message)])
}

pure command_words(command: Str) -> List[Str]? {
  let chars = [char for char in command]
  var item = ""
  var active = false
  var quote = ""
  var index = 0
  let words = collect {
    while index < chars.len() {
      let char = chars[index]
      if quote == "'" {
        if char == "'" { quote = "" } else { item += char }
      } else if quote == "\"" {
        if char == "\"" {
          quote = ""
        } else if char == "\\" and index + 1 < chars.len() and chars[index + 1] in ["\\", "\""] {
          index += 1
          item += chars[index]
        } else {
          item += char
        }
      } else if char in ["'", "\""] {
        quote = char
        active = true
      } else if char == "\\" {
        index += 1
        return null when index >= chars.len()
        item += chars[index]
        active = true
      } else if char in [" ", "\t", "\n", "\r"] {
        if active {
          yield item
          item = ""
          active = false
        }
      } else {
        item += char
        active = true
      }

      index += 1
    }

    return null when quote != ""
    yield item when active
  }
  words
}

pure valid_step(document: Object, job: Object, step: Object, target: Str) -> Bool {
  return false when "if" in job or "uses" in job or "if" in step
  return false when ("continue-on-error" in job and ! (field(job, "continue-on-error") is false)) or ("continue-on-error" in step and ! (field(
    step,
    "continue-on-error",
  ) is false))
  var shell: Any = null
  for scope in [step, job, document] {
    if "shell" in scope {
      shell = field(scope, "shell")
      break
    }

    let value = nested(scope, ["defaults", "run", "shell"])
    if value != null {
      shell = value
      break
    }
  }

  if shell != null {
    guard let name = shell.require(Str) else { return false }
    let names = name.split(" ")
    return false when names.is_empty() or names[0] not in ["sh", "bash"]
  }

  guard let command = field(step, "run").require(Str) else { return false }
  return false when "\n" in command.trim()
  for op in ["||", "&&", ";", "|", ">", "<"] { return false when op in command }
  guard let words = command_words(command) else { return false }
  return false when words.len() < 2 or words[0] != "make"
  let args = words[1..]
  return false unless [arg for arg in args if arg == target].len() == 1
  let assignment = rx"^[A-Za-z_][A-Za-z_0-9]*=(?:[A-Za-z0-9_./:$-]|\$\{\{ *[A-Za-z0-9_.]+ *\}\})*$"
  [arg for arg in args if arg != target and ! assignment.matches(arg)].is_empty()
}

type Approval = {pins: Map[Str, actions_pins.Pin], lock: Object}

proc action_data(root: Path, policy_dir: Path) -> Result[Approval] {
  let pins = actions_pins.parse((policy_dir / "actions.toml").read_text()?)?
  let file = root / ".github/workflows/actions.lock"
  var lock: Object = {}
  for path in [root / ".github", root / ".github/workflows", file] {
    fail "cannot read .github/workflows/actions.lock: lockfile path contains a symlink" when path.kind()? == "symlink"
  }

  if file.kind(follow_symlinks: true)? != null {
    fail "cannot read .github/workflows/actions.lock: expected a regular lockfile" unless file.kind()? == "file"
    let source = file.read_text() ?? { fail f"cannot read .github/workflows/actions.lock: {.message}" }
    let parsed = yaml.decode(source) ?? { fail f"cannot read .github/workflows/actions.lock: {.message}" }
    guard let decoded = parsed.require(Object) else {
      fail "cannot read .github/workflows/actions.lock: expected a v0.0.3 lockfile"
    }
    fail "cannot read .github/workflows/actions.lock: expected a v0.0.3 lockfile" unless field(decoded, "version") is "v0.0.3"
    let dependencies = intent.object_at(decoded, "dependencies") ?? { |_|
      fail "cannot read .github/workflows/actions.lock: expected dependencies and workflows mappings"
    }
    let coverage = intent.object_at(decoded, "workflows") ?? { |_|
      fail "cannot read .github/workflows/actions.lock: expected dependencies and workflows mappings"
    }
    for dep in dependencies {
      let commit = nested(dependencies, [dep.key, "commit"]).require(Str) ?? ""
      fail f"cannot read .github/workflows/actions.lock: invalid dependency commit for {dep.key}" unless rx"^sha1-[a-fA-F0-9]{40}$".matches(
        commit,
      )
    }

    for row in coverage {
      guard let entries = row.value.require(List[Str]) else {
        fail f"cannot read .github/workflows/actions.lock: invalid dependency list for {row.key}"
      }
      for key in entries {
        fail f"cannot read .github/workflows/actions.lock: invalid dependency in {row.key}" unless key in dependencies
      }
    }

    lock = decoded
  }

  Ok({pins, lock})
}

## Check the mutation lane, optionally requiring a particular cargo-mutants version.
export proc mutation(
  root: Path,
  repository: Str,
  tags: List[Str],
  policy_dir: Path,
  id = "mutation-lane",
  pin: Str? = null,
) -> Result[List[finding.Finding], Error] {
  let native = repository == "laputa-systems/buildlib" and "xsh" in tags and "python" not in tags and "rust" not in tags and pin == null
  let target = if native { "mutate-xsh" } else { "mutants-diff" }
  var rows = targets(root, repository, id, target)?
  let python = "python" in tags and "rust" not in tags
  if python { rows += locked_mutmut(root, repository, id)? }
  let files = workflows.files(root, repository, id, false)?
  rows += files.problems
  var sources: Map[Str, Str] = {}
  for relative in files.paths {
    let text = (root / relative).read_text()
    if let Ok(source) = text {
      sources = sources.set(relative, source)
    } else if let Err(problem) = text {
      rows += [finding.finding(repository, id, relative, f"cannot read workflow: {problem.message}", "operational")]
    }
  }

  if ! sources.is_empty() {
    let approval = action_data(root, policy_dir)
    if let Err(problem) = approval {
      return Ok(rows + [finding.finding(repository, id, null, problem.message, "operational")])
    }

    let pins = approval?.pins
    let lock = approval?.lock
    let head = run.capture --text --timeout=30s git -C $root symbolic-ref refs/remotes/origin/HEAD
    let reference = head.stdout.trim()
    let prefix = "refs/remotes/origin/"
    let candidate = if head.status.ok and reference.starts_with(prefix) {
      reference[prefix.count_chars()..]
    } else {
      ""
    }
    let branch = if candidate != "" and ! rx"\s".matches(candidate) { candidate } else { null }
    for relative in files.paths {
      continue when relative not in sources
      let parsed = yaml.decode(sources.get(relative)?)
      if let Err(problem) = parsed {
        rows += [
          finding.finding(repository, id, relative, f"cannot parse workflow YAML: {problem.message}", "operational"),
        ]
        continue
      }

      guard let document = parsed?.require(Object) else { continue }
      continue unless pr_trigger(document, branch)
      let jobs = field(document, "jobs").require(Object) ?? {}
      for job_entry in jobs {
        guard let raw_job = job_entry.value.require(Object) else { continue }
        let job = if field(raw_job, "if") is "github.event_name == 'pull_request'" {
          raw_job.remove("if")
        } else {
          raw_job
        }
        let items = field(job, "steps").require(List[Any]) ?? []
        let steps: List[Object] = collect {
          for item in items { if let Ok(step) = item.require(Object) { yield step } }
        }
        for index, step in steps {
          continue unless valid_step(document, job, step, target)
          if native {
            let step_env = field(step, "env").require(Object) ?? {}
            let command = "make mutate-xsh BASE=\"" + r"$BASE" + "\""
            continue unless (field(step, "run").require(Str) ?? "") == command
              and field(step_env, "BASE") is r"${{ github.event.pull_request.base.sha }}"
          }
          var checkout = false
          var tool = false
          for item in steps[..index] {
            continue when "if" in item or ("continue-on-error" in item and ! (field(item, "continue-on-error") is false))
            let parameters = field(item, "with").require(Object) ?? {}
            if action_ok(item, "actions/checkout", relative, pins, lock) and field(parameters, "fetch-depth") is 0 {
              checkout = true
            }

            if python {
              let value = field(parameters, "version").require(Str) ?? ""
              if action_ok(item, "astral-sh/setup-uv", relative, pins, lock) and rx"^[0-9]+\.[0-9]+\.[0-9]+$".matches(
                value,
              ) {
                tool = true
              }
            } else {
              let value = field(parameters, "tool").require(Str) ?? ""
              if action_ok(item, "taiki-e/install-action", relative, pins, lock) and (if let required = pin {
                value == f"cargo-mutants@{required}"
              } else {
                rx"^cargo-mutants@[0-9]+\.[0-9]+\.[0-9]+$".matches(value)
              }) {
                tool = true
              }

              # The XSH lane: buildlib's pinned setup installs the XSH
              # runtime and xsht the mutants-diff target runs.
              if action_ok(item, "laputa-systems/buildlib/setup", relative, pins, lock) {
                tool = true
              }
            }
          }

          # The XSH lane declares itself with SHARD=xsh (run assignment or
          # step env); its Makefile target bootstraps the pinned xsht, so
          # no tool step is needed.
          let step_env = field(step, "env").require(Object) ?? {}
          let lane = (field(step, "run").require(Str) ?? "") + " SHARD=" + (field(step_env, "SHARD").require(Str) ?? "")
          return Ok(rows) when checkout and (native or tool or "SHARD=xsh" in lane)
        }
      }
    }
  }

  let message = if native {
    "missing supported pull_request mutate-xsh job with full checkout and pull request base SHA"
  } else if python {
    "missing supported pull_request mutants-diff job with full checkout and pinned setup-uv"
  } else if let required = pin {
    f"missing supported pull_request mutants-diff job with full checkout and cargo-mutants pinned at {required}"
  } else {
    "missing supported pull_request mutants-diff job with full checkout and pinned cargo-mutants or buildlib setup"
  }
  Ok(rows + [finding.finding(repository, id, ".github/workflows", message)])
}

## Check one retention guarantee against a checkout and fleet policy.
export proc check(
  id: Str,
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, env, error] -> Result[List[finding.Finding], Error] {
  if id in ["strict-typing-profile", "make-coverage-target"] {
    return Ok([]) when "fork" in tags and "fork-diverged" not in tags
    return Ok([]) unless (root / "Cargo.toml").kind()? == "file"
  }

  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let loaded = policy(catalog)
  if let Err(problem) = loaded {
    return Ok([finding.finding(repository, id, policy_name, problem.message, "operational")])
  }

  let doc = loaded?
  if id in ["strict-profile", "strict-typing-profile"] {
    let entries = intent.object_at(doc, "strict-profile")?
    return Ok([]) when repository not in entries
    let requested = intent.field(intent.object_at(entries, repository)?, "settings").require(List[Str])?
    return strict(root, repository, id, requested)
  }

  let guarantee = if id == "make-coverage-target" { "coverage-target" } else { id }
  fail f"unknown retention rule {id}" unless guarantee in ["coverage-target", "mutation-lane"]
  let entries = intent.field(intent.object_at(doc, guarantee)?, "repositories").require(List[Str])?
  return Ok([]) when repository not in entries
  return targets(root, repository, id, "coverage") when guarantee == "coverage-target"
  mutation(root, repository, tags, catalog.parent() / "policy")
}
