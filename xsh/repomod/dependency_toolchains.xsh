##! Extract declared toolchain versions from repository manifests.

use dependency_model as model
use fleet.intent
use ownedpolicy

type Entry = {name: Str, version: Str, constraint: Str, resolution: Str, locator: Str}

type Parsed = {entries: List[Entry], issues: List[model.Issue]}

## Recognize files that declare toolchain versions.
export pure matches(path: Str) -> Bool {
  path.split("/")[-1] in [
    ".node-version",
    ".nvmrc",
    ".python-version",
    ".tool-versions",
    "rust-toolchain.toml",
    "package.json",
  ]
}

pure lines(text: Str) -> List[Str] {
  let normalized = text.replace("\r\n", with: "\n")
  rx"[\r\u{b}\u{c}\u{1c}\u{1d}\u{1e}\u{85}\u{2028}\u{2029}]".replace(normalized, with: "\n").split("\n")
}

pure resolution(version: Str) -> Str {
  if "*" in version or version in ["latest", "stable", "lts", "nightly"] { "declared_only" } else { "resolved" }
}

pure entry(name: Str, version: Str, line: Int) -> Entry {
  {name, version, constraint: version, resolution: resolution(version), locator: f"L{line}"}
}

pure parse(content: model.InputContent) -> Result[Parsed, Error] {
  let name = content.path.split("/")[-1]
  var entries: List[Entry] = []
  var issues: List[model.Issue] = []
  if name == "rust-toolchain.toml" {
    let decoded = codec.decode("toml", content.text)
    if let Ok(value) = decoded {
      let document = value.require(intent.Object) ?? {}
      let table = intent.field(document, "toolchain").require(intent.Object) ?? {}
      let channel = intent.field(table, "channel").require(Str) ?? ""
      if channel != "" { entries = [entry("rust", channel, 1)] }
    } else if let Err(problem) = decoded {
      issues = [model.issue("parse_error", "invalid TOML: " + problem.message, path: content.path)]
    }
  } else if name in [".node-version", ".nvmrc"] {
    for raw in lines(content.text) {
      let version = raw.split("#")[0].trim()
      if version != "" {
        entries = [entry("node", version, 1)]
        break
      }
    }
  } else if name == ".python-version" {
    for index, raw in lines(content.text) {
      let version = raw.trim()
      if version != "" and ! version.starts_with("#") { entries = [@entries, entry("python", version, index + 1)] }
    }
  } else if name == ".tool-versions" {
    for index, raw in lines(content.text) {
      let text = raw.split("#")[0].trim()
      let words = [word for word in rx"\s+".replace(text, with: " ").split(" ") if word != ""]
      if words.len() >= 2 and words[1] != "system" { entries = [@entries, entry(words[0], words[1], index + 1)] }
    }
  } else if name == "package.json" {
    let decoded = codec.decode("json", content.text)
    if let Ok(value) = decoded {
      let document = value.require(intent.Object) ?? {}
      let manager = intent.field(document, "packageManager").require(Str) ?? ""
      if manager != "" {
        let parts = manager.split("@")
        let version = if parts.len() > 1 { parts[1..].join("@") } else { "" }
        if parts.len() < 2 or parts[0] == "" or version == "" {
          issues = [
            model.issue(
              "dynamic_value",
              f"packageManager {ownedpolicy.repr(manager)} has no version",
              path: content.path,
              locator: "packageManager",
            ),
          ]
        } else {
          let pinned = version.split("+")[0]
          if pinned != "" {
            entries = [
              {
                name: parts[0],
                version: pinned,
                constraint: manager,
                resolution: if "+" in version { "resolved" } else { resolution(pinned) },
                locator: "packageManager",
              },
            ]
          }
        }
      }
    } else if let Err(problem) = decoded {
      issues = [model.issue("parse_error", "invalid JSON: " + problem.message, path: content.path)]
    }
  }

  Ok({entries, issues})
}

## Extract toolchain instances and their source evidence.
export pure extract(inputs: List[model.InputContent]) -> Result[model.AdapterResult, Error] {
  var projects: List[model.Project] = []
  var components: List[model.Component] = []
  var instances: List[model.Instance] = []
  var edges: List[model.Edge] = []
  var issues: List[model.Issue] = []
  var project_ids: Set[Str] = set.empty()
  var component_ids: Set[Str] = set.empty()
  var drafts: Set[Str] = set.empty()
  for content in inputs {
    let parsed = parse(content)?
    issues = issues + parsed.issues
    continue when parsed.entries.is_empty()
    let parts = content.path.split("/")
    let directory = if parts.len() == 1 { "." } else { parts[..parts.len() - 1].join("/") }
    let project_id = model.project_key(directory, "generic")
    if project_id not in project_ids {
      projects = [@projects, model.Project(id: project_id, ecosystem: "generic", directory:)]
      project_ids = project_ids.add(project_id)
    }

    for row in parsed.entries {
      let identifier = model.purl("toolchain", row.name, row.version)?
      let component = model.purl("toolchain", row.name)?
      let instance_id = identifier + "#"
      let source_kind = if content.vendored { "vendored" } else { "url" }
      let draft = f"toolchain:{row.name}:{row.version}"
      if draft not in drafts {
        if component not in component_ids {
          components = [
            @components,
            model.Component(purl: component, ecosystem: "toolchain", name: row.name, display_name: row.name),
          ]
          component_ids = component_ids.add(component)
        }

        instances = [@instances, model.instance(instance_id, identifier, component, row.version, source_kind)]
        drafts = drafts.add(draft)
      }

      edges = [
        @edges,
        model.Edge(
          from_id: project_id,
          to_id: instance_id,
          relation: "direct",
          scope: "toolchain",
          optional: false,
          constraint: row.constraint,
          resolved_version: row.version,
          condition: null,
          source_kind:,
          resolution: row.resolution,
          evidence: [
            model.Evidence(path: content.path, locator: row.locator),
          ],
        ),
      ]
    }
  }

  Ok(model.adapter_result(projects:, components:, instances:, edges:, issues:))
}
