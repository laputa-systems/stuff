##! The approved Node.js and pnpm versions, and the pnpm refresh from official release metadata.

use fleet.intent
use tools_lock

const release = rx"^v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$"
const pnpm_url = "https://registry.npmjs.org/-/package/pnpm/dist-tags"

type Version = {label: Str, fields: List[Str]}

## The versions TypeScript policy approves.
export type Approved = {node: Str, pnpm: Str}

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

pure pnpm_pin(source: Str) -> Result[Version, Error] {
  let parsed = codec.decode("toml", source)?.require(intent.Object)?
  fail "typescript-tools.toml must contain exactly a [pnpm] table" unless parsed.len() == 1 and "pnpm" in parsed
  let message = "typescript-tools.toml [pnpm] must contain one exact stable version"
  guard let row = intent.field(parsed, "pnpm").require(intent.Object) else { fail message }
  fail message unless row.len() == 1 and "version" in row
  guard let raw = intent.field(row, "version").require(Str) else { fail message }
  guard let pin = version(raw) else { fail message }
  Ok(pin)
}

## Read the approved versions: pnpm from typescript-tools.toml, and Node.js from the owned release that
## tools-lock.toml pins, so no approval names a Node.js the fleet doesn't build.
export proc approved(policy: Path) [fs, error] -> Result[Approved, Error] {
  let file = policy / "typescript-tools.toml"
  fail f"approved TypeScript tool pins are a symlink: {file}" when file.is_symlink() ?? false
  let source = file.read_text() ?? { fail f"cannot read approved TypeScript tool pins at {file}: {.message}" }
  let pnpm = pnpm_pin(source) ?? { fail f"cannot read approved TypeScript tool pins at {file}: {.message}" }
  let tools = tools_lock.read_policy(policy / "tools-lock.toml")?
  let entry = intent.field(tools, "node").require(intent.Object) ?? {}
  guard let node = version(intent.field(entry, "version").require(Str) ?? "") else {
    fail "tools-lock.toml [tools.node] must pin one exact stable version"
  }
  Ok(Approved(node: node.label, pnpm: pnpm.label))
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

## Validate the approved pin and select a release from decoded official metadata.
export pure plan(source: Str, dist_tags: Any) -> Result[Str, Error] {
  let current = pnpm_pin(source)?
  let pnpm = select_pnpm(dist_tags, current.fields[0])?
  fail f"upstream reported an older pnpm release; refusing to replace {current.label} with {pnpm.label}" when greater(
    current,
    pnpm,
  )
  Ok(f"[pnpm]\nversion = \"{pnpm.label}\"\n")
}

## Fetch official metadata and return the validated replacement.
export proc refresh(source: Str) [net, error] -> Result[Str, Error] {
  let _ = pnpm_pin(source)?
  guard let pnpm_reply = net.request({
    method: "GET",
    url: pnpm_url,
    headers: [{name: "User-Agent", value: "repomod"}],
    timeout: 30s,
    max_body_bytes: 8388608,
    redirects: 10,
  }) else { |problem| fail f"cannot read official pnpm dist-tags: {problem.message}" }
  fail f"cannot read official pnpm dist-tags: HTTP {pnpm_reply.status}" unless pnpm_reply.status >= 200 and pnpm_reply.status < 300
  guard let pnpm_text = pnpm_reply.body.utf8() else { |problem|
    fail f"cannot read official pnpm dist-tags: {problem.message}"
  }
  guard let dist_tags = codec.decode("json", pnpm_text) else { |problem|
    fail f"cannot read official pnpm dist-tags: {problem.message}"
  }
  plan(source, dist_tags)
}
