##! Extract Git submodule declarations and their gitlink commits.

use dependency_model as model

type Section = {name: Str, path: Str?, url: Str?, branch: Str?, line: Int}

type Parsed = {sections: List[Section], issues: List[model.Issue]}

type Ref = {key: Str, name: Str, ecosystem: Str, source_kind: Str, url: Str, commit: Str?, purl: Str}

## Recognize the root Git submodule manifest.
export pure matches(path: Str) -> Bool { path == ".gitmodules" }

pure unquote(text: Str) -> Str { rx"""^"+|"+$""".replace(text, with: "") }

pure parse(content: model.InputContent) -> Parsed {
  let source = rx"[\r\u{b}\u{c}\u{1c}\u{1d}\u{1e}\u{85}\u{2028}\u{2029}]".replace(
    content.text.replace("\r\n", with: "\n"),
    with: "\n",
  )
  var current: Section? = null
  var sections: List[Section] = []
  for index, raw in source.split("\n") {
    let text = raw.trim()
    continue when text == "" or text.starts_with("#") or text.starts_with(";")
    if text.starts_with("[submodule ") {
      if current != null { sections = [@sections, current] }
      let rest = text["[submodule ".count_chars()..]
      let name = if rest.ends_with("]") { rest[..rest.count_chars() - 1] } else { rest }
      current = {name: unquote(name.trim()), path: null, url: null, branch: null, line: index + 1}
      continue
    }

    continue when current == null or "=" not in text
    let parts = text.split("=")
    let key = parts[0].trim().lower()
    let value = unquote(parts[1..].join("=").trim())
    var updated = current ?? Section(name: "", path: null, url: null, branch: null, line: 1)
    if key == "path" { updated.path = value }
    if key == "url" { updated.url = value }
    if key == "branch" { updated.branch = value }
    current = updated
  }

  if current != null { sections = [@sections, current] }
  var valid: List[Section] = []
  var issues: List[model.Issue] = []
  for item in sections {
    if item.path == null or item.path == "" or item.url == null or item.url == "" {
      issues = [
        @issues,
        model.issue(
          "dynamic_value",
          f"submodule {item.name} has no path or url",
          path: content.path,
          locator: f"L{item.line}",
        ),
      ]
    } else {
      valid = [@valid, item]
    }
  }

  {sections: valid, issues}
}

pure github(raw: Str) -> Str? {
  let value = raw.trim()
  var path = ""
  if value.starts_with("git@github.com:") {
    path = value["git@github.com:".count_chars()..]
  } else if value.starts_with("https://") or value.starts_with("http://") or value.starts_with("ssh://") {
    let clean = model.redact_url(value, drop_query_and_fragment: true)
    let components = clean.split("://")
    return null unless components.len() == 2
    let location = components[1].split("/")
    let host = location[0].split(":")[0].lower()
    return null unless host == "github.com"
    path = location[1..].join("/")
    while path.starts_with("/") { path = path[1..] }
  } else {
    return null
  }

  if path.ends_with(".git") { path = path[..path.count_chars() - 4] }
  if path.ends_with("/") { path = path[..path.count_chars() - 1] }
  let parts = path.split("/")
  if parts.len() == 2 and parts[0] != "" and parts[1] != "" { path } else { null }
}

pure reference(item: Section, vendored: Bool, commit: Str?) -> Result[Ref, Error] {
  let raw = item.url ?? ""
  let source_kind = if vendored { "vendored" } else { "git" }
  if let name = github(raw) {
    let url = "https://github.com/" + name
    return Ok(
      Ref(key: "github:" + name, name:, ecosystem: "github", source_kind:, url:, commit:, purl: model.purl("github", name)?),
    )
  }

  let url = model.redact_url(raw, drop_query_and_fragment: true)
  let trimmed = rx"/+$".replace(url, with: "")
  var name = trimmed.split("/")[-1]
  if name.ends_with(".git") { name = name[..name.count_chars() - 4] }
  if name == "" { name = item.name }
  Ok(
    Ref(
      key: "git:" + url,
      name:,
      ecosystem: "git",
      source_kind:,
      url:,
      commit:,
      purl: model.purl("git", name, qualifiers: {vcs_url: url})?,
    ),
  )
}

## Extract submodule instances and their source evidence.
export pure extract(inputs: List[model.InputContent]) -> Result[model.AdapterResult, Error] {
  var projects: List[model.Project] = []
  var components: List[model.Component] = []
  var instances: List[model.Instance] = []
  var edges: List[model.Edge] = []
  var issues: List[model.Issue] = []
  var project_ids: Set[Str] = set.empty()
  var component_ids: Set[Str] = set.empty()
  var instance_ids: Set[Str] = set.empty()
  var drafts: Set[Str] = set.empty()
  for content in inputs {
    let parts = content.path.split("/")
    let directory = if parts.len() == 1 { "." } else { parts[..parts.len() - 1].join("/") }
    let project_id = model.project_key(directory, "generic")
    if project_id not in project_ids {
      projects = [@projects, model.Project(id: project_id, ecosystem: "generic", directory:)]
      project_ids = project_ids.add(project_id)
    }

    let found = parse(content)
    issues = issues + found.issues
    let links = {link.path: link.object_id for link in content.gitlinks}
    for item in found.sections {
      let commit = if let Ok(value) = links.get(item.path ?? "") { value } else { null }
      let ref = reference(item, content.vendored, commit)?
      let instance_id = ref.purl + "#"
      if ref.key not in drafts {
        if ref.purl not in component_ids {
          components = [
            @components,
            model.Component(purl: ref.purl, ecosystem: ref.ecosystem, name: ref.name, display_name: ref.name),
          ]
          component_ids = component_ids.add(ref.purl)
        }

        if instance_id not in instance_ids {
          instances = [
            @instances,
            model.instance(instance_id, ref.purl, ref.purl, null, ref.source_kind, vcs_url: ref.url, commit: ref.commit),
          ]
          instance_ids = instance_ids.add(instance_id)
        }

        drafts = drafts.add(ref.key)
      }

      edges = [
        @edges,
        model.Edge(
          from_id: project_id,
          to_id: instance_id,
          relation: "direct",
          scope: "build",
          optional: false,
          constraint: item.branch,
          resolved_version: null,
          condition: null,
          source_kind: ref.source_kind,
          resolution: if commit == null {
            "declared_only"
          } else {
            "resolved"
          },
          evidence: [
            model.Evidence(path: content.path, locator: f"L{item.line}"),
          ],
        ),
      ]
    }
  }

  Ok(model.adapter_result(projects:, components:, instances:, edges:, issues:))
}
