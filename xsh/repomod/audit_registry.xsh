##! Registry latest versions and npm release histories.
use audit_publications as publications
use casefold
use fleet.intent

type Object = Map[Str, Any]

## Optional mirror endpoints.
export type RegistrySources = {cargo: Str?, npm: Str?, python: Str?}

## Latest value and advanced throttle state.
export type LatestOutcome = {version: Str?, pacer: publications.Pacer, error: Str?}

## Published versions and their epoch seconds.
export type ReleaseHistory = {latest: Str, published: Map[Str, Float]}

pure field(value: Object, key: Str) -> Any { intent.field(value, key) }

pure object(value: Any) -> Object { value.require(Object) ?? {} }

pure nonempty(value: Any) -> Str? {
  guard let text = value.require(Str) else { return null }
  if text == "" { null } else { text }
}

pure strip_slash(value: Str) -> Str {
  var result = value
  while result.ends_with("/") { result = result[..result.byte_len() - 1] }
  result
}

pure quote(value: Str, at_safe = false) -> Str {
  let data = bytes.from_text(value)
  let hex = "0123456789ABCDEF"
  var result = ""
  for i in range(data.len()) {
    let c = data.byte_at(i) ?? 0
    if (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c in [45, 46, 95, 126] or (at_safe and c == 64) {
      result += data[i..i + 1] as Str
    } else {
      result += "%" + hex[c / 16..c / 16 + 1] + hex[c % 16..c % 16 + 1]
    }
  }

  result
}

## Detect Python-compatible prerelease labels.
export pure prerelease(version: Str) -> Bool {
  "-" in version or rx"(?i)(?:[._]|\d)(?:a|alpha|b|beta|c|rc|pre|preview|dev)\d*$".matches(version)
}

pure version_key(version: Str) -> List[Str] {
  var clean = version.trim()
  if clean.starts_with("v") { clean = clean[1..] }
  if clean.starts_with("V") { clean = clean[1..] }
  clean = clean.split("+")[0].split("-")[0]
  let result = collect {
    for part in clean.split(".") {
      let groups = rx"^([0-9]+)".captures(part)
      break when groups.is_empty()
      let normalized = rx"^0+".replace(groups[1], with: "")
      yield if normalized == "" { "0" } else { normalized }
    }
  }
  if result.is_empty() { ["0"] } else { result }
}

pure less(a: Str, b: Str) -> Bool {
  let left = version_key(a)
  let right = version_key(b)
  let length = if left.len() < right.len() { left.len() } else { right.len() }
  for i in range(length) {
    guard left[i].byte_len() == right[i].byte_len() else { return left[i].byte_len() < right[i].byte_len() }
    return left[i] < right[i] when left[i] != right[i]
  }

  left.len() < right.len()
}

pure best(versions: List[Str]) -> Str? {
  let stable = [v for v in versions if ! prerelease(v)]
  let candidates = if stable.is_empty() { versions } else { stable }
  guard ! candidates.is_empty() else { return null }
  var result = candidates[0]
  for v in candidates { if less(result, v) { result = v } }
  result
}

pure normalize_python(name: Str) -> Str { casefold.fold(rx"[-_.]+".replace(name, with: "-")) }

pure normalize_rust(name: Str) -> Str { casefold.fold(name.replace("_", with: "-")) }

## Compute a cargo sparse index shard.
export pure cargo_path(name: Str) -> Str {
  let n = casefold.fold(name)
  let chars = [item.text for item in rx"(?us).".find(n)]
  if chars.len() == 1 {
    f"1/{n}"
  } else if chars.len() == 2 {
    f"2/{n}"
  } else if chars.len() == 3 {
    f"3/{chars[0]}/{n}"
  } else {
    let first = if chars.is_empty() { "" } else { chars[..2].join("") }
    let second = if chars.is_empty() { "" } else { chars[2..4].join("") }
    f"{first}/{second}/{n}"
  }
}

pure escape_go(name: Str) -> Str {
  var result = ""
  for item in rx"(?us).".find(name) {
    let c = item.text
    if c != c.lower() and c == c.upper() { result += "!" + c.lower() } else { result += c }
  }

  [quote(part) for part in result.split("/")].join("/")
}

pure npm_latest(doc: Object) -> Str? {
  if let tagged = nonempty(field(object(field(doc, "dist-tags")), "latest")) { return tagged }
  best([entry.key for entry in object(field(doc, "versions"))])
}

pure simple_latest(text: Str, name: Str) -> Str? {
  let normalized = normalize_python(name)
  let versions: List[Str] = collect {
    for found in rx"(?i)<a\s[^>]*>([^<]+)</a>".find(text) {
      var stem = rx"(?i)<a\s[^>]*>([^<]+)</a>".captures(found.text)[1].trim()
      for suffix in [".tar.gz", ".tar.bz2", ".tar.xz", ".zip", ".whl", ".tgz"] {
        if stem.lower().ends_with(suffix) {
          stem = stem[..stem.byte_len() - suffix.byte_len()]
          break
        }
      }

      let groups = rx"^(.+?)-(\d[^-]*)".captures(stem)
      yield groups[2] when ! groups.is_empty() and normalize_python(groups[1]) == normalized
    }
  }
  best(versions)
}

pure truthy(raw: Any) -> Bool {
  guard raw != null else { return false }
  if let Ok(value) = raw.require(Bool) { return value }
  if let Ok(value) = raw.require(Str) { return value != "" }
  if let Ok(value) = raw.require(Int) { return value != 0 }
  if let Ok(value) = raw.require(Float) { return value != 0.0 }
  if let Ok(value) = raw.require(List[Any]) { return ! value.is_empty() }
  if let Ok(value) = raw.require(Object) { return ! value.is_empty() }
  true
}

pure index_latest(text: Str, name: Str) -> Str? {
  let versions: List[Str] = collect {
    for line in text.split("\n") {
      continue when line.trim() == ""
      let decoded = json.decode(line) ?? { |_| return null }
      guard let record = decoded.require(Object) else { continue }
      guard let version = field(record, "vers").require(Str) else { continue }
      let record_name = field(record, "name").require(Str) ?? ""
      continue when normalize_rust(record_name) != normalize_rust(name)
      continue when truthy(field(record, "yanked"))
      yield version
    }
  }
  best(versions)
}

proc get(url: Str, fixtures: List[publications.Reply]?) [net, error] -> Str? {
  if let replies = fixtures {
    for item in replies {
      if item.url == url { return if item.status >= 200 and item.status < 300 { item.body } else { null } }
    }

    return null
  }

  let response = net.request({
    method: "GET",
    url,
    headers: [{name: "User-Agent", value: "repomod"}],
    timeout: 30s,
    redirects: 10,
    max_body_bytes: 9223372036854775807,
  })
  guard let reply = response else { return null }
  return null unless reply.status >= 200 and reply.status < 300
  if let Ok(value) = reply.body.utf8() { value } else { null }
}

pure document(body: Str?) -> Object {
  guard let text = body else { return {} }
  let data = json.decode(text) ?? { |_| return {} }
  object(data)
}

## Fetch one latest version; null fixtures permit network, fixtures are offline replies.
export proc latest(
  ecosystem: Str,
  name: Str,
  sources: RegistrySources?,
  pacer: publications.Pacer,
  fixtures: List[publications.Reply]?,
) [net, time, error, io] -> Result[LatestOutcome, Error] {
  var version = null
  var state = pacer
  var problem = null
  let selected = sources ?? RegistrySources(cargo: null, npm: null, python: null)
  if ecosystem == "pypi" {
    if let index = selected.python {
      version = simple_latest(get(strip_slash(index) + "/" + normalize_python(name) + "/", fixtures) ?? "", name)
    } else {
      let doc = document(get("https://pypi.org/pypi/" + quote(name) + "/json", fixtures))
      version = nonempty(field(object(field(doc, "info")), "version"))
    }
  } else if ecosystem == "npm" {
    let encoded = quote(name, at_safe: true)
    if let index = selected.npm {
      version = npm_latest(document(get(strip_slash(index) + "/" + encoded, fixtures)))
    } else {
      version = nonempty(field(document(get("https://registry.npmjs.org/" + encoded + "/latest", fixtures)), "version"))
    }
  } else if ecosystem == "crates" {
    if let index = selected.cargo {
      let base = if index.starts_with("sparse+") { index[7..] } else { index }
      version = index_latest(get(strip_slash(base) + "/" + cargo_path(name), fixtures) ?? "", name)
    } else {
      let fetched = publications.crates_document(
        "https://crates.io/api/v1/crates/" + quote(name),
        state,
        fixtures,
        0,
        0,
        false,
      )?
      state = fetched.pacer
      problem = fetched.error
      let crate = object(field(fetched.document ?? {}, "crate"))
      version = if let stable = nonempty(field(crate, "max_stable_version")) {
        stable
      } else {
        nonempty(field(crate, "max_version"))
      }
    }
  } else if ecosystem == "go" {
    version = nonempty(
      field(document(get("https://proxy.golang.org/" + escape_go(name) + "/@latest", fixtures)), "Version"),
    )
  }

  Ok(LatestOutcome(version:, pacer: state, error: problem))
}

proc timestamp(raw: Str) [time, error] -> Float? {
  let pattern = rx"^(\d{4})-?(\d{2})-?(\d{2})(?:[Tt ](\d{2}):?(\d{2}):?(\d{2})(?:[.,](\d+))?(Z|[+-]\d{2}:?\d{2})?)?$"
  let groups = pattern.captures(raw)
  return null when groups.is_empty()
  let year = groups[1].parse_int() ?? 0
  let month = groups[2].parse_int() ?? 0
  let day = groups[3].parse_int() ?? 0
  let hour = groups[4].parse_int() ?? 0
  let minute = groups[5].parse_int() ?? 0
  let second = groups[6].parse_int() ?? 0
  let zone = groups[8]
  var offset = 0
  if zone.starts_with("+") or zone.starts_with("-") {
    let digits = zone[1..].replace(":", with: "")
    let hours = digits[..2].parse_int() ?? 99
    let minutes = digits[2..].parse_int() ?? 99
    return null when hours > 23 or minutes > 59
    offset = (hours * 3600 + minutes * 60) * (if zone.starts_with("-") { -1 } else { 1 })
  }

  let epoch = time.from_calendar(year, month, day, hour:, minute:, second:, utc: zone != "") ?? { |_| return null }
  let fraction = ("0." + groups[7]).parse_float() ?? 0.0
  epoch.float() / 1000000000.0 - offset.float() + fraction
}

## Fetch npm release times, ignoring malformed times and prereleases when latest is stable.
export proc release_history(
  name: Str,
  registry: Str?,
  fixtures: List[publications.Reply]?,
) [net, time, error] -> Result[ReleaseHistory?, Error] {
  let base = if let value = registry { strip_slash(value) } else { "https://registry.npmjs.org" }
  let doc = document(get(base + "/" + quote(name, at_safe: true), fixtures))
  guard let selected = npm_latest(doc) else { return Ok(null) }
  guard let times = field(doc, "time").require(Object) else { return Ok(null) }
  var published: Map[Str, Float] = {}
  for entry in times {
    continue when entry.key in ["created", "modified"]
    continue when prerelease(entry.key) and ! prerelease(selected)
    guard let raw = entry.value.require(Str) else { continue }
    guard let epoch = timestamp(raw) else { continue }
    published = published.set(entry.key, epoch)
  }

  Ok(ReleaseHistory(latest: selected, published:))
}

## Cargo release compiler floor and normal/build requirements.
export type CrateRelease = {rust_version: Str?, requirements: List[List[Any]]}

## Cargo release lookup and advanced shared crates.io pacer.
export type CrateReleaseOutcome = {release: CrateRelease?, pacer: publications.Pacer}

pure crate_requirements(entries: List[Any], mirror: Bool) -> List[List[Any]] {
  let result: List[List[Any]] = collect {
    for raw in entries {
      guard let entry = raw.require(Object) else { continue }
      let kind = field(entry, "kind").require(Str) ?? ""
      continue when kind not in ["normal", "build"] or truthy(field(entry, "optional"))
      let key = if mirror { "name" } else { "crate_id" }
      guard let dependency = field(entry, key).require(Str) else { continue }
      guard let requirement = field(entry, "req").require(Str) else { continue }
      let alias = field(entry, "package")
      let selected: Any = if mirror and truthy(alias) { alias } else { dependency }
      yield [selected, requirement]
    }
  }
  result
}

## Fetch a crate release and its dependency requirements from a mirror or crates.io.
export proc crate_release(
  name: Str,
  version: Str,
  index: Str?,
  pacer: publications.Pacer,
  fixtures: List[publications.Reply]?,
) [net, time, error, io] -> Result[CrateReleaseOutcome, Error] {
  if let source = index {
    let base = if source.starts_with("sparse+") { source[7..] } else { source }
    guard let text = get(strip_slash(base) + "/" + cargo_path(name), fixtures) else {
      return Ok(CrateReleaseOutcome(release: null, pacer:))
    }
    let records: List[Object] = collect {
      for line in text.split("\n") {
        continue when line.trim() == ""
        let decoded = json.decode(line) ?? { |_| return Ok(CrateReleaseOutcome(release: null, pacer:)) }
        if let Ok(record) = decoded.require(Object) { yield record when field(record, "vers") is Str }
      }
    }
    for record in records {
      let record_name = field(record, "name").require(Str) ?? ""
      continue when normalize_rust(record_name) != normalize_rust(name) or field(record, "vers") != version
      guard let entries = field(record, "deps").require(List[Any]) else {
        return Ok(CrateReleaseOutcome(release: null, pacer:))
      }
      let release = CrateRelease(nonempty(field(record, "rust_version")), crate_requirements(entries, true))
      return Ok(CrateReleaseOutcome(release:, pacer:))
    }

    return Ok(CrateReleaseOutcome(release: null, pacer:))
  }

  let url = "https://crates.io/api/v1/crates/" + quote(name) + "/" + quote(version)
  let first = publications.crates_document(url, pacer, fixtures, 0, 0, false)?
  if first.error != null { return Ok(CrateReleaseOutcome(release: null, pacer: first.pacer)) }
  let second = publications.crates_document(
    url + "/dependencies",
    first.pacer,
    fixtures,
    first.cursor,
    first.clock_ns,
    false,
  )?
  if second.error != null { return Ok(CrateReleaseOutcome(release: null, pacer: second.pacer)) }
  guard let detail = field(first.document ?? {}, "version").require(Object) else {
    return Ok(CrateReleaseOutcome(release: null, pacer: second.pacer))
  }
  guard let entries = field(second.document ?? {}, "dependencies").require(List[Any]) else {
    return Ok(CrateReleaseOutcome(release: null, pacer: second.pacer))
  }
  let release = CrateRelease(nonempty(field(detail, "rust_version")), crate_requirements(entries, false))
  Ok(CrateReleaseOutcome(release:, pacer: second.pacer))
}
