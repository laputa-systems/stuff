##! Shared dependency inventory records and identity helpers.

## Current inventory schema.
export const SCHEMA_VERSION = 1

## A tracked input path and Git object ID.
export type InputFile = {path: Str, blob: Str}

## A source location supporting a dependency edge.
export type Evidence = {path: Str, locator: Str}

## A project within a repository.
export type Project = {id: Str, ecosystem: Str, directory: Str}

## An ecosystem package independent of its version.
export type Component = {purl: Str, ecosystem: Str, name: Str, display_name: Str}

## One source and version of a component.
export type Instance = {
  id: Str,
  purl: Str,
  component: Str,
  version: Str?,
  source_kind: Str,
  context: Str,
  registry_url: Str?,
  repository_url: Str?,
  vcs_url: Str?,
  commit: Str?,
  first_party: Bool,
}

## A dependency relationship and its source evidence.
export type Edge = {
  from_id: Str,
  to_id: Str,
  relation: Str,
  scope: Str,
  optional: Bool,
  constraint: Str?,
  resolved_version: Str?,
  condition: Str?,
  source_kind: Str,
  resolution: Str,
  evidence: List[Evidence],
}

## A coverage problem.
export type Issue = {kind: Str, message: Str, path: Str?, locator: Str?}

## Dependency inventory for one repository.
export type RepositoryData = {
  repository: Str,
  tags: List[Str],
  inputs: List[InputFile],
  inputs_fingerprint: Str,
  projects: List[Project],
  components: List[Component],
  instances: List[Instance],
  edges: List[Edge],
  issues: List[Issue],
  schema: Int,
}

## An index row for a repository snapshot.
export type IndexEntry = {commit: Str?, inputs_fingerprint: Str, state: Str}

## A tracked submodule location and object ID.
export type Gitlink = {path: Str, object_id: Str}

## Decoded source input to a dependency adapter.
export type InputContent = {path: Str, text: Str, vendored: Bool, gitlinks: List[Gitlink]}

## Adapter extraction output.
export type AdapterResult = {
  projects: List[Project],
  components: List[Component],
  instances: List[Instance],
  edges: List[Edge],
  issues: List[Issue],
}

## Create an instance with the default optional source metadata.
export pure instance(
  id: Str,
  purl: Str,
  component: Str,
  version: Str?,
  source_kind: Str,
  context = "",
  registry_url: Str? = null,
  repository_url: Str? = null,
  vcs_url: Str? = null,
  commit: Str? = null,
  first_party = false,
) -> Instance {
  {id, purl, component, version, source_kind, context, registry_url, repository_url, vcs_url, commit, first_party}
}

## Create a coverage issue with no source location.
export pure issue(kind: Str, message: Str, path: Str? = null, locator: Str? = null) -> Issue {
  {kind, message, path, locator}
}

## Create an input without vendored or gitlink metadata.
export pure input_content(path: Str, text: Str, vendored = false, gitlinks: List[Gitlink] = []) -> InputContent {
  {path, text, vendored, gitlinks}
}

## Create an empty adapter result.
export pure adapter_result(
  projects: List[Project] = [],
  components: List[Component] = [],
  instances: List[Instance] = [],
  edges: List[Edge] = [],
  issues: List[Issue] = [],
) -> AdapterResult { {projects, components, instances, edges, issues} }

## Create a repository inventory with empty extracted data.
export pure repository_data(
  repository: Str,
  tags: List[Str],
  inputs: List[InputFile],
  inputs_fingerprint: Str,
) -> RepositoryData {
  {
    repository,
    tags,
    inputs,
    inputs_fingerprint,
    projects: [],
    components: [],
    instances: [],
    edges: [],
    issues: [],
    schema: SCHEMA_VERSION,
  }
}

## Return the severity associated with a coverage kind.
export pure severity(kind: Str) -> Str {
  if kind in [
    "checkout_missing",
    "origin_mismatch",
    "default_ref_missing",
    "git_failure",
    "parse_error",
    "lock_mismatch",
  ] {
    "error"
  } else {
    "gap"
  }
}

## Derive repository state, with unavailable taking priority over failure.
export pure state(issues: List[Issue]) -> Str {
  for item in issues {
    return "unavailable" when item.kind in ["checkout_missing", "origin_mismatch", "default_ref_missing"]
  }

  for item in issues { return "failed" when severity(item.kind) == "error" }
  if issues.is_empty() { "complete" } else { "partial" }
}

## Name a project from its directory and ecosystem.
export pure project_key(directory: Str, ecosystem: Str) -> Str {
  let suffix = if ecosystem == "generic" { "repo" } else { ecosystem }
  f"{directory}:{suffix}"
}

## Percent-encode a URL component, optionally retaining path separators.
export pure quote(value: Str, slash: Bool) -> Str {
  let input = bytes.from_text(value)
  let hex = "0123456789ABCDEF"
  var output = ""
  for index in range(input.len()) {
    let b = input.byte_at(index) ?? 0
    if (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or (b >= 48 and b <= 57) or b in [45, 46, 95, 126] or (slash and b == 47) {
      output += input[index..index + 1] as Str
    } else {
      let hi = b / 16
      let lo = b % 16
      output += "%" + hex[hi..hi + 1] + hex[lo..lo + 1]
    }
  }

  output
}

pure valid_literal(authority: Str) -> Bool {
  let matched = rx"^\[([^\]]+)\](?::.*)?$".captures(authority)
  return false when matched.is_empty()
  let host = matched[1]
  return true when rx"^[vV][0-9a-fA-F]+\..+$".matches(host)
  let parts = host.split("%")
  return false when parts.len() > 2 or parts[-1] == ""
  let address = parts[0]
  let halves = address.split("::")
  return false when halves.len() > 2
  var count = 0
  var ipv4 = false
  for half in halves {
    continue when half == ""
    for word in half.split(":") {
      return false when ipv4
      if "." in word {
        return false unless address.ends_with(":" + word) and count < 7
        let octets = word.split(".")
        return false unless octets.len() == 4
        for octet in octets {
          return false unless rx"^(0|[1-9][0-9]{0,2})$".matches(octet) and (octet.parse_uint() ?? 256) <= 255
        }

        ipv4 = true
        count += 2
      } else {
        return false unless rx"^[a-fA-F0-9]{1,4}$".matches(word)
        count += 1
      }
    }
  }

  if halves.len() == 2 { count < 8 } else { count == 8 }
}

## Remove URL credentials, optionally dropping query strings and fragments.
export pure redact_url(value: Str, drop_query_and_fragment = false) -> Str {
  var input = rx"^[\x00-\x20]+".replace(value, with: "")
  input = input.replace("\n", with: "").replace("\r", with: "").replace("\t", with: "")
  let marker = rx"^[A-Za-z][A-Za-z0-9+.-]*:".find(input)
  var scheme = ""
  if ! marker.is_empty() {
    let raw = marker[0].text
    scheme = raw[..raw.count_chars() - 1].lower()
    input = input[raw.count_chars()..]
  }

  var authority = ""
  var has_authority = false
  if input.starts_with("//") {
    has_authority = true
    let tail = input[2..]
    let end_match = rx"[/?#]".find(tail)
    let tail_bytes = bytes.from_text(tail)
    let end = if end_match.is_empty() { tail_bytes.len() } else { end_match[0].start }
    authority = tail_bytes[..end] as Str
    input = tail_bytes[end..] as Str
    return "[redacted-invalid-url]" when rx"[⁇⁈⁉℀℁℅℆⩴︓︖﹕﹖﹟﹫＃／：？＠]".matches(authority)
    if "@" in authority { authority = authority.split("@")[-1] }
    if ("[" in authority or "]" in authority) and ! valid_literal(authority) { return "[redacted-invalid-url]" }
  }

  if drop_query_and_fragment {
    let end_match = rx"[?#]".find(input)
    if ! end_match.is_empty() { input = bytes.from_text(input)[..end_match[0].start] as Str }
  } else {
    let parts = input.split("#")
    let before = parts[0]
    let fragment = parts[1..].join("#")
    let query_parts = before.split("?")
    let path = query_parts[0]
    let query = query_parts[1..].join("?")
    input = path + (if query == "" { "" } else { "?" + query }) + (if fragment == "" { "" } else { "#" + fragment })
  }

  let prefix = if scheme == "" { "" } else { scheme + ":" }
  prefix + (if has_authority { "//" + authority } else { "" }) + input
}

## Remove credentials, queries and fragments from URL substrings.
export pure redact_urls(value: Str) -> Str {
  let matches = rx"(?u)[A-Za-z][A-Za-z0-9+.-]*://[^\s\x22'<>]+".find(value)
  let source = bytes.from_text(value)
  var cursor = 0
  var result = ""
  for found in matches {
    result += source[cursor..found.start] as Str + redact_url(found.text, drop_query_and_fragment: true)
    cursor = found.end
  }

  result + source[cursor..] as Str
}

pure identity(value: Str) -> Str { value }

## Construct a package URL, redacting URLs before encoding qualifier values.
export pure purl(
  ecosystem: Str,
  name: Str,
  version: Str? = null,
  qualifiers: Map[Str, Str] = {},
  subpath: Str? = null,
) -> Result[Str, Error] {
  fail "invalid package name" when name == "" or name.starts_with("/") or name.ends_with("/")
  var value = "pkg:" + ecosystem + "/" + [quote(part, false) for part in name.split("/")].join("/")
  if let v = version { value += "@" + quote(v, false) }
  let keys = [key for {key, value: _} in qualifiers] |> sort-by(identity) |> collect()
  if ! keys.is_empty() {
    let pairs = [quote(k, false) + "=" + quote(redact_urls(qualifiers.get(k) ?? ""), false) for k in keys]
    value += "?" + pairs.join("&")
  }

  if let sub = subpath { if sub != "" { value += "#" + quote(sub, true) } }
  Ok(value)
}
