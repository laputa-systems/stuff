##! Group committed inputs by dependency parser in discovery order.

use dependency_actions as actions
use dependency_artifact_locks as artifact_locks
use dependency_cargo as cargo
use dependency_cloudflare as cloudflare
use dependency_cmake as cmake
use dependency_containers as containers
use dependency_go as go
use dependency_installs as installs
use dependency_javascript as javascript
use dependency_model as model
use dependency_orange as orange
use dependency_python as python
use dependency_submodules as submodules
use dependency_swift as swift
use dependency_toolchains as toolchains
use dependency_zig as zig
use registry_report

## Parser names for a tracked path, in extraction precedence order.
export pure matching(path: Str) -> List[Str] {
  var names = []
  names += ["cargo"] when cargo.matches(path)
  names += ["python"] when python.matches(path)
  names += ["javascript"] when javascript.matches(path)
  names += ["go"] when go.matches(path)
  names += ["swift"] when swift.matches(path)
  names += ["zig"] when zig.matches(path)
  names += ["actions"] when actions.matches(path)
  names += ["containers"] when containers.matches(path)
  names += ["toolchains"] when toolchains.matches(path)
  names += ["submodules"] when submodules.matches(path)
  names += ["cmake"] when cmake.matches(path)
  names += ["cloudflare"] when cloudflare.matches(path)
  names += ["orange"] when orange.matches(path)
  names += ["installs"] when installs.matches(path)
  names += ["artifact-locks"] when artifact_locks.matches(path)
  names
}

pure parse(
  name: Str,
  items: List[model.InputContent],
  policy: registry_report.Policy,
) -> Result[model.AdapterResult, Error] {
  return cargo.extract(items, policy.cargo_source, policy.cargo_native) when name == "cargo"
  return python.extract(items, policy.python_index) when name == "python"
  return javascript.extract(items, policy.npm_registry) when name == "javascript"
  return go.extract(items) when name == "go"
  return swift.extract(items) when name == "swift"
  return zig.extract(items) when name == "zig"
  return actions.extract(items) when name == "actions"
  return containers.extract(items) when name == "containers"
  return toolchains.extract(items) when name == "toolchains"
  return submodules.extract(items) when name == "submodules"
  return cmake.extract(items) when name == "cmake"
  return cloudflare.extract(items) when name == "cloudflare"
  return orange.extract(items) when name == "orange"
  return installs.extract(items) when name == "installs"
  return artifact_locks.extract(items) when name == "artifact-locks"
  fail f"unknown dependency parser: {name}"
}

## Preserve the first encounter order of parsers and report failures as coverage issues.
export pure extract(
  inputs: List[model.InputContent],
  labels: Map[Str, Str],
  policy: registry_report.Policy,
) -> model.AdapterResult {
  var groups: Map[Str, List[model.InputContent]] = {}
  var order = []
  var issues: List[model.Issue] = []
  for item in inputs {
    let names = matching(item.path)
    if names.is_empty() {
      let label = labels.get(item.path) ?? item.path
      issues += [model.issue("unsupported_format", f"no parser for {label}", path: item.path)]
    }

    for name in names {
      order += [name] unless name in groups
      groups = groups.set(name, (groups.get(name) ?? []) + [item])
    }
  }

  var projects: List[model.Project] = []
  var components: List[model.Component] = []
  var instances: List[model.Instance] = []
  var edges: List[model.Edge] = []
  for name in order {
    let result = parse(name, groups.get(name) ?? [], policy)
    if let Err(problem) = result {
      issues += [model.issue("parse_error", model.redact_urls(f"{name}: {problem.message}"))]
      continue
    }

    if let Ok(data) = result {
      projects += data.projects
      components += data.components
      instances += data.instances
      edges += data.edges
      issues += data.issues
    }
  }

  model.adapter_result(projects, components, instances, edges, issues)
}
