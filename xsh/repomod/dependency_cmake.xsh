##! Extract literal CMake package and fetch declarations.

use casefold
use dependency_model as model
use ownedpolicy

const package_keywords = [
  "REQUIRED",
  "QUIET",
  "COMPONENTS",
  "OPTIONAL_COMPONENTS",
  "CONFIG",
  "MODULE",
  "NO_MODULE",
  "EXACT",
  "GLOBAL",
  "IMPORTED_TARGET",
  "NO_CMAKE_PATH",
  "NO_CMAKE_ENVIRONMENT_PATH",
  "NO_SYSTEM_ENVIRONMENT_PATH",
  "NO_CMAKE_PACKAGE_REGISTRY",
  "NO_CMAKE_BUILDS_PATH",
  "NO_CMAKE_SYSTEM_PATH",
  "NO_CMAKE_INSTALL_PREFIX",
]
const declare_keywords = [
  "URL",
  "URL_HASH",
  "URL_MD5",
  "GIT_REPOSITORY",
  "GIT_TAG",
  "GIT_SHALLOW",
  "SOURCE_DIR",
  "BINARY_DIR",
  "DOWNLOAD_EXTRACT_TIMESTAMP",
  "DOWNLOAD_NO_EXTRACT",
  "TIMEOUT",
  "INACTIVITY_TIMEOUT",
  "EXCLUDE_FROM_ALL",
  "USES_TERMINAL_DOWNLOAD",
  "USES_TERMINAL_UPDATE",
  "USES_TERMINAL_CONFIGURE",
  "USES_TERMINAL_BUILD",
  "USES_TERMINAL_INSTALL",
  "USES_TERMINAL_TEST",
  "TLS_VERIFY",
  "TLS_CAINFO",
  "NETRC",
  "HTTP_USERNAME",
  "HTTP_PASSWORD",
]

type Statement = {name: Str, arguments: Str, line: Int}

type Ref = {
  name: Str,
  source_kind: Str,
  source_key: Str,
  ecosystem: Str,
  vcs_url: Str?,
  commit: Str?,
  qualifiers: Map[Str, Str],
}

type Found = {ref: Ref, scope: Str, resolution: Str, constraint: Str?}

type Resolved = {found: List[Found], issues: List[model.Issue]}

## Match CMakeLists.txt in any directory.
export pure matches(path: Str) -> Bool { path.split("/")[-1] == "CMakeLists.txt" }

pure strip_comments(text: Str) -> Str {
  var output = ""
  var quoted = false
  var escaped = false
  var comment = false
  for char in text {
    if comment {
      if char == "\n" {
        comment = false
        output += char
      } else {
        output += " "
      }

      continue
    }

    if quoted {
      if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { quoted = false }
      output += char
      continue
    }

    if char == "\"" {
      quoted = true
      output += char
    } else if char == "#" {
      comment = true
      output += " "
    } else {
      output += char
    }
  }

  output
}

pure matching(text: Str, start: Int) -> Int? {
  var depth = 1
  var index = start
  var quoted = false
  var escaped = false
  while index < text.count_chars() {
    let char = text[index..index + 1]
    if quoted {
      if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { quoted = false }
    } else if char == "\"" {
      quoted = true
    } else if char == "(" {
      depth += 1
    } else if char == ")" {
      depth -= 1
      return index when depth == 0
    }

    index += 1
  }

  null
}

pure commands(text: Str) -> List[Statement] {
  let source = strip_comments(text)
  var index = 0
  var line = 1
  let result: List[Statement] = collect {
    while index < source.count_chars() {
      let char = source[index..index + 1]
      if char == "\n" {
        line += 1
        index += 1
        continue
      }

      if (rx"(?u)^\w$".matches(char) and ! rx"(?u)^\d$".matches(char)) or char == "_" {
        let start = index
        while index < source.count_chars() and rx"(?u)^\w$".matches(source[index..index + 1]) { index += 1 }
        let name = source[start..index]
        var probe = index
        while probe < source.count_chars() and source[probe..probe + 1] in [" ", "\t"] { probe += 1 }
        if probe < source.count_chars() and source[probe..probe + 1] == "(" {
          let end = matching(source, probe + 1)
          break when end == null
          let arguments = source[probe + 1..end]
          yield Statement(name:, arguments:, line:)
          line += source[probe..end].split("\n").len() - 1
          index = end + 1
        }

        continue
      }

      index += 1
    }
  }
  result
}

pure tokens(arguments: Str) -> List[Str] {
  var current = ""
  var depth = 0
  var quoted = false
  var escaped = false
  let found: List[Str] = collect {
    for char in arguments {
      if quoted {
        if escaped {
          current += char
          escaped = false
        } else if char == "\\" {
          escaped = true
        } else if char == "\"" {
          quoted = false
        } else {
          current += char
        }

        continue
      }

      if char == "\"" {
        quoted = true
      } else if char == "(" {
        depth += 1
        current += char
      } else if char == ")" {
        depth -= 1
        current += char
      } else if rx"(?u)^\s$".matches(char) and depth == 0 {
        if current != "" {
          yield current
          current = ""
        }
      } else {
        current += char
      }
    }

    yield current when current != ""
  }
  found
}

pure dynamic(path: Str, line: Int, message: Str) -> model.Issue {
  model.issue("dynamic_value", model.redact_urls(message), path, f"L{line}")
}

pure system_ref(name: Str, vendored: Bool) -> Ref {
  Ref(
    name:,
    source_kind: if vendored {
      "vendored"
    } else {
      "registry"
    },
    source_key: "cmake:" + name,
    ecosystem: "system",
    vcs_url: null,
    commit: null,
    qualifiers: {},
  )
}

pure declared(ref: Ref, scope: Str, resolution: Str, constraint: Str?) -> Found {
  Found(ref:, scope:, resolution:, constraint:)
}

pure find_package(words: List[Str], command: Statement, path: Str, vendored: Bool) -> Resolved {
  return Resolved(found: [], issues: []) when words.is_empty()
  let name = words[0]
  if name == "" or "$" in name {
    let shown = ownedpolicy.repr(name)
    return Resolved(found: [], issues: [dynamic(path, command.line, f"find_package name {shown} is not literal")])
  }

  var version = null
  for word in words[1..] {
    let upper = word.upper() == word and word.lower() != word
    if word not in package_keywords and rx"(?u)^\d".matches(word) and ! upper {
      version = word
      break
    }
  }

  let issues: List[model.Issue] = collect {
    if version != null and "$" in version {
      let shown = ownedpolicy.repr(version)
      yield dynamic(path, command.line, f"find_package version {shown} is not literal")
      version = null
    }
  }
  let ref = system_ref(name, vendored)
  Resolved(found: [declared(ref, "system", "declared_only", version)], issues:)
}

pure pkg_modules(words: List[Str], command: Statement, path: Str, vendored: Bool) -> Resolved {
  return Resolved(found: [], issues: []) when words.is_empty()
  var found: List[Found] = []
  var issues: List[model.Issue] = []
  for token in words[1..] {
    continue when token in package_keywords
    var name = token
    var version = null
    for separator in [">=", "<=", "=", ">", "<"] {
      if separator in token {
        let parts = token.split(separator)
        name = parts[0]
        version = parts[1..].join(separator)
        break
      }
    }

    if name == "" or "$" in name {
      let shown = ownedpolicy.repr(name)
      issues += [dynamic(path, command.line, f"pkg_check_modules name {shown} is not literal")]
      continue
    }

    if version != null and "$" in version {
      let shown = ownedpolicy.repr(version)
      issues += [dynamic(path, command.line, f"pkg_check_modules version {shown} is not literal")]
      version = null
    }

    found += [declared(system_ref(name, vendored), "system", "declared_only", version)]
  }

  Resolved(found:, issues:)
}

pure declare(words: List[Str], command: Statement, path: Str, vendored: Bool) -> Resolved {
  return Resolved(found: [], issues: []) when words.is_empty()
  let name = words[0]
  if name == "" or "$" in name {
    let shown = ownedpolicy.repr(name)
    return Resolved(found: [], issues: [dynamic(path, command.line, f"{command.name} name {shown} is not literal")])
  }

  var values: Map[Str, Str] = {}
  var index = 1
  while index < words.len() {
    let key = words[index]
    if key in declare_keywords and index + 1 < words.len() {
      values = values.set(key, words[index + 1])
      index += 2
      continue
    }

    index += 1
  }

  if "URL" in values {
    let url = values.get("URL") ?? ""
    if "$" in url { return Resolved(found: [], issues: [dynamic(path, command.line, f"{name} URL is not literal")]) }
    let target = model.redact_url(url, drop_query_and_fragment: true)
    var checksum: Str? = if "URL_HASH" in values { values.get("URL_HASH") ?? "" } else { null }
    let issues: List[model.Issue] = collect {
      if checksum != null and "$" in checksum {
        yield dynamic(path, command.line, f"{name} URL_HASH is not literal")
        checksum = null
      }
    }
    let ref = Ref(
      name:,
      source_kind: if vendored {
        "vendored"
      } else {
        "url"
      },
      source_key: "cmake:url:" + target,
      ecosystem: "artifact",
      vcs_url: null,
      commit: null,
      qualifiers: {download_url: target},
    )
    return Resolved(
      found: [declared(ref, "build", if checksum == null { "declared_only" } else { "resolved" }, checksum)],
      issues:,
    )
  }

  if "GIT_REPOSITORY" in values {
    let repository = values.get("GIT_REPOSITORY") ?? ""
    if "$" in repository {
      return Resolved(found: [], issues: [dynamic(path, command.line, f"{name} GIT_REPOSITORY is not literal")])
    }

    let url = model.redact_url(repository, drop_query_and_fragment: true)
    var tag: Str? = if "GIT_TAG" in values { values.get("GIT_TAG") ?? "" } else { null }
    let issues: List[model.Issue] = collect {
      if tag != null and "$" in tag {
        yield dynamic(path, command.line, f"{name} GIT_TAG is not literal")
        tag = null
      }
    }
    let commit = if tag != null and rx"\A[0-9a-f]{40}\z".matches(tag) { tag } else { null }
    let ref = Ref(
      name:,
      source_kind: if vendored {
        "vendored"
      } else {
        "git"
      },
      source_key: "cmake:git:" + url,
      ecosystem: "git",
      vcs_url: url,
      commit:,
      qualifiers: {vcs_url: url},
    )
    return Resolved(
      found: [declared(ref, "build", if commit == null { "declared_only" } else { "resolved" }, tag)],
      issues:,
    )
  }

  Resolved(found: [], issues: [dynamic(path, command.line, f"{name} declares no URL or GIT_REPOSITORY")])
}

pure resolve(command: Statement, path: Str, vendored: Bool) -> Resolved {
  let words = tokens(command.arguments)
  let name = casefold.fold(command.name)
  return find_package(words, command, path, vendored) when name == "find_package"
  return pkg_modules(words, command, path, vendored) when name == "pkg_check_modules"
  if name in ["fetchcontent_declare", "externalproject_add"] { return declare(words, command, path, vendored) }
  Resolved(found: [], issues: [])
}

pure directory(path: Str) -> Str {
  let parts = path.split("/")
  return "." when parts.len() == 1
  var parent = parts[..parts.len() - 1].join("/")
  while parent.ends_with("/") and parent != "/" { parent = parent[..parent.count_chars() - 1] }
  if parent == "" { if path.starts_with("/") { "/" } else { "." } } else { parent }
}

pure ref_purl(ref: Ref) -> Result[Str, Error] { model.purl(ref.ecosystem, ref.name, qualifiers: ref.qualifiers) }

## Extract CMake dependency declarations, source locations and coverage issues.
export pure extract(inputs: List[model.InputContent]) -> Result[model.AdapterResult, Error] {
  var projects: List[model.Project] = []
  var project_ids: Set[Str] = set.empty()
  var refs: List[Ref] = []
  var ref_keys: Set[Str] = set.empty()
  var edges: List[model.Edge] = []
  var issues: List[model.Issue] = []
  for input in inputs {
    let dir = directory(input.path)
    let project_id = model.project_key(dir, "generic")
    if project_id not in project_ids {
      project_ids = project_ids.add(project_id)
      projects += [model.Project(id: project_id, ecosystem: "generic", directory: dir)]
    }

    for command in commands(input.text) {
      let result = resolve(command, input.path, input.vendored)
      issues += result.issues
      for item in result.found {
        let ref = item.ref
        if ref.source_key not in ref_keys {
          ref_keys = ref_keys.add(ref.source_key)
          refs += [ref]
        }

        let target = ref_purl(ref)? + "#"
        edges += [
          model.Edge(
            from_id: project_id,
            to_id: target,
            relation: "direct",
            scope: item.scope,
            optional: false,
            constraint: item.constraint,
            resolved_version: null,
            condition: null,
            source_kind: ref.source_kind,
            resolution: item.resolution,
            evidence: [
              model.Evidence(path: input.path, locator: f"L{command.line}"),
            ],
          ),
        ]
      }
    }
  }

  var components: List[model.Component] = []
  var seen: Set[Str] = set.empty()
  var instances: List[model.Instance] = []
  for ref in refs {
    let purl = ref_purl(ref)?
    if purl not in seen {
      seen = seen.add(purl)
      components += [model.Component(purl:, ecosystem: ref.ecosystem, name: ref.name, display_name: ref.name)]
    }

    instances += [
      model.instance(purl + "#", purl, purl, null, ref.source_kind, vcs_url: ref.vcs_url, commit: ref.commit),
    ]
  }

  Ok(model.AdapterResult(projects:, components:, instances:, edges:, issues:))
}
