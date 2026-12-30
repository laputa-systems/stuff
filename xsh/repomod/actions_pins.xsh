##! Refresh approved action pins from complete GitHub tag histories.

use casefold
use fleet.github
use fleet.intent

type Object = Map[Str, Any]

## An approved action version and commit.
export type Pin = {channel: Str, version: Str, sha: Str}

type Candidate = {label: Str, parts: List[Str]}

const version_pattern = rx"^v([0-9]+)(?:\.([0-9]+))?(?:\.([0-9]+))?$"
const channel_pattern = rx"^v([0-9]+)$"
const sha_pattern = rx"^[0-9a-fA-F]{40}$"

pure field(object: Object, key: Str) -> Any { intent.field(object, key) }

## Validate the action pin policy before requesting upstream data.
export pure parse(source: Str) -> Result[Map[Str, Pin], Error] {
  let decoded = codec.decode("toml", source)?.require(Object)?
  guard let actions = field(decoded, "actions").require(Object) else {
    fail "actions.toml must contain an [actions] table"
  }
  var pins: Map[Str, Pin] = {}
  for action in toml.declared_keys(source, path: ["actions"])? {
    let raw = field(actions, action)
    guard let details = raw.require(Object) else { fail "actions.toml contains an invalid action entry" }
    let channel = field(details, "channel").require(Str) ?? ""
    let version = field(details, "version").require(Str) ?? ""
    let sha = field(details, "sha").require(Str) ?? ""
    if ! channel_pattern.matches(channel) or ! version_pattern.matches(version) or ! sha_pattern.matches(sha) {
      fail f"invalid approved pin for {action}"
    }

    fail f"invalid approved pin for {action}" unless channel_pattern.captures(channel)[1] == version_pattern.captures(
      version,
    )[1]
    pins = pins.set(casefold.fold(action), Pin(channel:, version:, sha: sha.lower()))
  }

  Ok(pins)
}

## Determine whether workflow steps may use the pinned full release tag.
export pure lock_policy(pin: Pin) -> Str {
  if pin.version != pin.channel and rx"^v[0-9]+\.[0-9]+\.[0-9]+$".matches(pin.version) {
    "release-tag"
  } else {
    "inline-sha"
  }
}

## Render the approved reference for a lockable workflow step or an inline-only use.
export pure action_ref(name: Str, pin: Pin, lockable: Bool) -> Str {
  let version = if lockable and lock_policy(pin) == "release-tag" { pin.version } else { pin.sha }
  f"{name}@{version}"
}

pure normalized(part: Str) -> Str {
  var result = part
  while result.byte_len() > 1 and result.starts_with("0") { result = result[1..] }
  if result == "" { "0" } else { result }
}

pure candidate(label: Str) -> Candidate {
  let groups = version_pattern.captures(label)
  Candidate(label:, parts: [normalized(part) for part in groups[1..]])
}

pure compare_number(left: Str, right: Str) -> Int {
  guard left.byte_len() == right.byte_len() else { return if left.byte_len() > right.byte_len() { 1 } else { -1 } }
  if left == right { 0 } else if left > right { 1 } else { -1 }
}

pure newer(left: Candidate, right: Candidate) -> Bool {
  for index, part in left.parts {
    let order = compare_number(part, right.parts[index])
    return order > 0 when order != 0
  }

  left.label > right.label
}

## Choose the newest stable version and refuse incomplete older listings.
export pure select(action: Str, pin: Pin, tags: List[Str]) -> Result[Str, Error] {
  var best: Candidate? = null
  for tag in tags {
    continue unless version_pattern.matches(tag)
    let current = candidate(tag)
    if best == null or newer(current, best) { best = current }
  }

  guard let selected = best else { fail f"GitHub did not report a stable version for {action} in {pin.channel}" }
  let current = candidate(pin.version)
  for index, part in selected.parts {
    let order = compare_number(part, current.parts[index])
    if order < 0 {
      fail f"GitHub reported only older versions for {action}; refusing to replace {pin.version} with {selected.label}"
    }

    break when order > 0
  }

  Ok(selected.label)
}

pure repository_parts(action: Str) -> Result[List[Str]] {
  let names = action.split("/")
  fail f"invalid GitHub Action repository {action}" unless names.len() == 2 and names[0] != "" and names[1] != ""
  Ok(names)
}

pure query_repository(alias: Str, action: Str, body: Str) -> Result[Str] {
  let names = repository_parts(action)?
  let owner = codec.encode("json", names[0])?
  let repo = codec.encode("json", names[1])?
  Ok(f"{alias}: repository(owner: {owner}, name: {repo}) {{ {body} }}")
}

proc ask(connection: github.Client, query: Str) -> Result[Object] {
  let replies = github.exchange(connection, [github.Call(path: "graphql", query:)])?
  let answer = replies[0]
  fail answer.error when answer.error != null
  let document = answer.value.require(Object) ?? {}
  let errors = field(document, "errors").require(List[Object]) ?? []
  if ! errors.is_empty() {
    let messages = [field(row, "message").require(Str) ?? "GitHub GraphQL error" for row in errors]
    fail messages.join("; ")
  }

  guard let data = field(document, "data").require(Object) else { fail "GitHub GraphQL returned no data" }
  Ok(data)
}

proc fetch_tags(connection: github.Client, names: List[Str]) -> Result[Map[Str, List[Str]]] {
  var result: Map[Str, List[Str]] = {}
  var offset = 0
  while offset < names.len() {
    let end = if offset + 20 < names.len() { offset + 20 } else { names.len() }
    let batch = names[offset..end]
    var active = [index for index in range(batch.len())]
    var cursors: Map[Str, Str] = {}
    var seen: Map[Str, List[Str]] = {}
    for name in batch { result = result.set(name, []) }
    while ! active.is_empty() {
      var clauses = []
      for index in active {
        let alias = f"a{index}"
        let after = if alias in cursors { codec.encode("json", cursors.get(alias)?)? } else { "null" }
        let body = f"refs(first: 100, refPrefix: \"refs/tags/\", after: {after}) " + "{ nodes { name } pageInfo { hasNextPage endCursor } }"
        clauses = [@clauses, query_repository(alias, batch[index], body)?]
      }

      let data = ask(connection, "query { " + clauses.join(" ") + " }")?
      var next = []
      for index in active {
        let alias = f"a{index}"
        let name = batch[index]
        let repo = field(data, alias).require(Object) ?? {}
        let refs = field(repo, "refs").require(Object) ?? {}
        guard let nodes = field(refs, "nodes").require(List[Object]) else {
          fail f"GitHub returned invalid tag refs for {name}"
        }
        var tags = result.get(name)?
        for node in nodes {
          guard let tag = field(node, "name").require(Str) else { fail f"GitHub returned invalid tag refs for {name}" }
          if tag.starts_with("v") { tags = [@tags, tag] }
        }

        result = result.set(name, tags)
        let page = field(refs, "pageInfo").require(Object) ?? {}
        guard let more = field(page, "hasNextPage").require(Bool) else {
          fail f"GitHub returned invalid tag refs for {name}"
        }
        let ending = field(page, "endCursor")
        fail f"GitHub returned invalid tag refs for {name}" unless "endCursor" in page and (ending == null or ending is Str)
        if more {
          let cursor = field(page, "endCursor").require(Str) ?? ""
          let previous = seen.get(alias) ?? []
          fail f"GitHub returned an invalid tag pagination cursor for {name}" when cursor == "" or cursor in previous
          seen = seen.set(alias, [@previous, cursor])
          cursors = cursors.set(alias, cursor)
          next = [@next, index]
        }
      }

      active = next
    }

    offset = end
  }

  Ok(result)
}

## Unwrap up to six GitHub tag objects to a commit SHA.
export pure commit_sha(raw: Any) -> Str? {
  var node = raw
  for _ in range(6) {
    let object = node.require(Object) ?? {}
    let kind = field(object, "__typename").require(Str) ?? ""
    if kind == "Commit" {
      let sha = field(object, "oid").require(Str) ?? ""
      return if rx"^[0-9a-f]{40}$".matches(sha) { sha } else { null }
    }

    return null unless kind == "Tag"
    return null unless field(object, "oid") is Str
    node = field(object, "target")
  }

  null
}

proc resolve(connection: github.Client, selected: Map[Str, Str], names: List[Str]) -> Result[Map[Str, Str]] {
  var result: Map[Str, Str] = {}
  var selection = "__typename oid"
  for _ in range(5) { selection = "__typename oid ... on Tag { target { " + selection + " } }" }
  var offset = 0
  while offset < names.len() {
    let end = if offset + 20 < names.len() { offset + 20 } else { names.len() }
    let batch = names[offset..end]
    var clauses = []
    for index, name in batch {
      let alias = f"a{index}"
      let ref_name = codec.encode("json", "refs/tags/" + selected.get(name)?)?
      let body = f"ref(qualifiedName: {ref_name}) " + "{ target { " + selection + " } }"
      clauses = [@clauses, query_repository(alias, name, body)?]
    }

    let data = ask(connection, "query { " + clauses.join(" ") + " }")?
    for index, name in batch {
      let repo = field(data, f"a{index}").require(Object) ?? {}
      let reference = field(repo, "ref").require(Object) ?? {}
      let sha = commit_sha(field(reference, "target"))
      let tag = selected.get(name)?
      guard let found = sha else { fail f"GitHub tag {name}@{tag} did not resolve to a commit" }
      result = result.set(name, found)
    }

    offset = end
  }

  Ok(result)
}

## Select and render approved pins from complete tag and commit observations.
export pure render(source: Str, tags: Map[Str, List[Str]], commits: Map[Str, Str]) -> Result[Str, Error] {
  let pins = parse(source)?
  let names = pins.keys() |> sort |> collect()
  var lines = []
  for name in names {
    if name == "laputa-systems/buildlib/ci-filter" {
      let pin = pins.get(name)?
      lines += [f"[actions.\"{name}\"]", f"channel = \"{pin.channel}\"", f"version = \"{pin.version}\"", f"sha = \"{pin.sha}\"", ""]
      continue
    }
    let selected = select(name, pins.get(name)?, tags.get(name) ?? [])?
    let sha = commits.get(name) ?? ""
    fail f"GitHub tag {name}@{selected} did not resolve to a commit" unless rx"^[0-9a-f]{40}$".matches(sha)
    let channel = selected.split(".")[0]
    let key = codec.encode("json", name)?
    lines = [
      @lines,
      f"[actions.{key}]",
      f"channel = \"{channel}\"",
      f"version = \"{selected}\"",
      f"sha = \"{sha}\"",
      "",
    ]
  }

  let output = lines.join("\n")
  let _ = parse(output)?
  Ok(output)
}

## Refresh policy text using fully paginated GitHub tag and commit reads.
export proc refresh(source: Str) [net, process, env, time, error] -> Result[Str, Error] {
  let pins = parse(source)?
  let names = [name for name in pins.keys() if name != "laputa-systems/buildlib/ci-filter"] |> sort |> collect()
  let connection = github.client()
  let tags = fetch_tags(connection, names)?
  var selected: Map[Str, Str] = {}
  for name in names { selected = selected.set(name, select(name, pins.get(name)?, tags.get(name) ?? [])?) }
  let commits = resolve(connection, selected, names)?
  render(source, tags, commits)
}
