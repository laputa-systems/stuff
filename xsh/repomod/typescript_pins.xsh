##! Refresh approved Node.js and pnpm versions from official release metadata.

use fleet.intent

const release = rx"^v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$"
const node_url = "https://nodejs.org/dist/index.json"
const pnpm_url = "https://registry.npmjs.org/-/package/pnpm/dist-tags"

type Version = {label: Str, fields: List[Str]}

type Pins = {node: Version, pnpm: Version}

pure version(label: Str) -> Version? {
  return null unless release.matches(label)
  let normalized = if label.starts_with("v") { label[1..] } else { label }
  {label: normalized, fields: normalized.split(".")}
}

pure greater(left: Version, right: Version) -> Bool {
  for index, value in left.fields {
    let other = right.fields[index]
    if value.count_chars() != other.count_chars() { return value.count_chars() > other.count_chars() }
    return value > other when value != other
  }

  false
}

pure pins(source: Str) -> Result[Pins, Error] {
  let parsed = codec.decode("toml", source)?.require(intent.Object)?
  fail "typescript-tools.toml must contain exactly [node] and [pnpm] tables" unless parsed.len() == 2 and "node" in parsed and "pnpm" in parsed
  let values: List[Version] = collect {
    for name in ["node", "pnpm"] {
      let message = f"typescript-tools.toml [{name}] must contain one exact stable version"
      guard let row = intent.field(parsed, name).require(intent.Object) else { fail message }
      fail message unless row.len() == 1 and "version" in row
      guard let raw = intent.field(row, "version").require(Str) else { fail message }
      guard let parsed_version = version(raw) else { fail message }
      yield parsed_version
    }
  }
  Ok({node: values[0], pnpm: values[1]})
}

pure select_node(index: Any) -> Result[Version, Error] {
  guard let rows = index.require(List[Any]) else { fail "official Node.js release index must be a list" }
  var best: Version? = null
  for raw in rows {
    let row = raw.require(intent.Object) ?? {}
    let label = intent.field(row, "version").require(Str) ?? ""
    if let candidate = version(label) {
      if best == null or greater(candidate, best) { best = candidate }
    }
  }

  guard let selected = best else { fail "official Node.js release index has no stable versions" }
  Ok(selected)
}

pure select_pnpm(index: Any, major: Str) -> Result[Version, Error] {
  guard let rows = index.require(intent.Object) else { fail "official pnpm dist-tags must be a mapping" }
  var best: Version? = null
  for row in rows {
    let label = row.value.require(Str) ?? ""
    if let candidate = version(label) {
      continue unless candidate.fields[0] == major
      if best == null or greater(candidate, best) { best = candidate }
    }
  }

  guard let selected = best else { fail f"official pnpm dist-tags have no stable pnpm {major} release" }
  Ok(selected)
}

pure finish(current: Pins, node: Version, pnpm: Version) -> Result[Str, Error] {
  fail f"upstream reported an older Node.js release; refusing to replace {current.node.label} with {node.label}" when greater(
    current.node,
    node,
  )
  fail f"upstream reported an older pnpm release; refusing to replace {current.pnpm.label} with {pnpm.label}" when greater(
    current.pnpm,
    pnpm,
  )
  Ok(f"[node]\nversion = \"{node.label}\"\n\n[pnpm]\nversion = \"{pnpm.label}\"\n")
}

## Validate the approved pins and select releases from decoded official metadata.
export pure plan(source: Str, node_index: Any, dist_tags: Any) -> Result[Str, Error] {
  let current = pins(source)?
  let node = select_node(node_index)?
  let pnpm = select_pnpm(dist_tags, current.pnpm.fields[0])?
  finish(current, node, pnpm)
}

## Fetch official metadata concurrently and return the validated replacement.
export proc refresh(source: Str) [net, error] -> Result[Str, Error] {
  let current = pins(source)?
  let requests = [
    {
      method: "GET",
      url,
      headers: [{name: "User-Agent", value: "repomod"}],
      timeout: 30s,
      max_body_bytes: 8388608,
      redirects: 10,
    }
    for url in [node_url, pnpm_url]
  ]
  let replies = net.request_many({requests, concurrency: 2})?
  guard let node_reply = replies[0] else { |problem| fail f"cannot read official Node.js releases: {problem.message}" }
  fail f"cannot read official Node.js releases: HTTP {node_reply.status}" unless node_reply.status >= 200 and node_reply.status < 300
  guard let node_text = node_reply.body.utf8() else { |problem|
    fail f"cannot read official Node.js releases: {problem.message}"
  }
  guard let node_index = codec.decode("json", node_text) else { |problem|
    fail f"cannot read official Node.js releases: {problem.message}"
  }
  let node = select_node(node_index)?
  guard let pnpm_reply = replies[1] else { |problem| fail f"cannot read official pnpm dist-tags: {problem.message}" }
  fail f"cannot read official pnpm dist-tags: HTTP {pnpm_reply.status}" unless pnpm_reply.status >= 200 and pnpm_reply.status < 300
  guard let pnpm_text = pnpm_reply.body.utf8() else { |problem|
    fail f"cannot read official pnpm dist-tags: {problem.message}"
  }
  guard let dist_tags = codec.decode("json", pnpm_text) else { |problem|
    fail f"cannot read official pnpm dist-tags: {problem.message}"
  }
  let pnpm = select_pnpm(dist_tags, current.pnpm.fields[0])?
  finish(current, node, pnpm)
}
