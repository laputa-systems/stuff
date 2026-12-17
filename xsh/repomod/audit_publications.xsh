##! Resolve package publication URLs and download sizes.
use audit_catalog as catalog
use casefold
use fleet.intent

type Object = Map[Str, Any]

## One ecosystem and package name.
export type Package = {ecosystem: Str, name: Str}

## One ecosystem, package name and version.
export type Versioned = {ecosystem: Str, name: Str, version: Str}

## A package and its published source URLs.
export type SourceRow = {package: Package, urls: List[Str]}

## A version and its registry-reported size.
export type SizeRow = {package: Versioned, size: catalog.PackageSize}

## Crates.io latest version and repository URLs.
export type CrateRecord = {latest: Str?, urls: List[Str]}

## A crate and its record, with null for an unpublished crate.
export type CrateRow = {name: Str, record: CrateRecord?}

## Explicit monotonic state; the caller serializes operations sharing it.
export type Pacer = {next_ns: Int}

## One scripted HTTP response used for offline qualification.
export type Reply = {url: Str, status: Int, body: Str?, retry_after: Str?}

## Crate resolution plus pacing state and a possible throttle-budget failure.
export type CrateOutcome = {rows: List[CrateRow], pacer: Pacer, error: Str?}

## Package sizes plus the advanced shared pacing state.
export type SizeOutcome = {rows: List[SizeRow], pacer: Pacer}

type Fetch = {reply: Reply?, cursor: Int}

## Crate metadata and timing state after retries or a rate limit.
export type CrateFetch = {document: Object?, pacer: Pacer, cursor: Int, clock_ns: Int, error: Str?}

const api = "https://crates.io/api/v1/crates"

pure field(data: Object, key: Str) -> Any { intent.field(data, key) }

pure object(raw: Any) -> Object { raw.require(Object) ?? {} }

pure nonempty(raw: Any) -> Str? {
  guard let value = raw.require(Str) else { return null }
  if value == "" { null } else { value }
}

pure python_scalar(raw: Any) -> Str {
  if let Ok(value) = raw.require(Str) { return value }
  return "None" when raw == null
  return "True" when raw is true
  return "False" when raw is false
  if let Ok(value) = raw.require(Int) { return f"{value}" }
  if let Ok(value) = raw.require(Float) { return f"{value}" }
  codec.encode("json", raw) ?? ""
}

pure quote(value: Str, at_safe = false) -> Str {
  let raw = bytes.from_text(value)
  let hex = "0123456789ABCDEF"
  var result = ""
  for index in range(raw.len()) {
    let c = raw.byte_at(index) ?? 0
    if (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c in [45, 46, 95, 126] or (at_safe and c == 64) {
      result += raw[index..index + 1] as Str
    } else {
      result += "%" + hex[c / 16..c / 16 + 1] + hex[c % 16..c % 16 + 1]
    }
  }

  result
}

## Return distinct, trimmed source links in their original order.
export pure url_candidates(values: List[Any]) -> List[Str] {
  var result = []
  for raw in values {
    let value = if let Ok(table) = raw.require(Object) { field(table, "url") } else { raw }
    guard let url = value.require(Str) else { continue }
    let trimmed = url.trim()
    if trimmed != "" and trimmed not in result { result += [trimmed] }
  }

  result
}

## Decode one npm or PyPI source document, preserving PyPI URL declaration order.
export pure source_urls(ecosystem: Str, name: Str, body: Str?) -> Result[List[Str], Error] {
  guard let source = body else { return Ok([]) }
  let raw = json.decode(source) ?? { |_| fail "source document could not be read" }
  guard let doc = raw.require(Object) else { fail "source document returned malformed data" }
  if ecosystem == "npm" { return Ok(url_candidates([field(doc, "repository"), field(doc, "homepage")])) }
  if ecosystem == "pypi" {
    guard let info = field(doc, "info").require(Object) else { fail f"PyPI returned malformed data for {name}" }
    let project_urls = object(field(info, "project_urls"))
    let ordered = json.declared_keys(source, path: ["info", "project_urls"]) ?? []
    let values: List[Any] = collect {
      for entry in ordered { if let Ok(value) = project_urls.get(entry) { yield value } }
      yield field(info, "home_page")
    }
    return Ok(url_candidates(values))
  }

  Ok([])
}

proc request(url: Str, fixtures: List[Reply]?, cursor: Int, accept_json: Bool) [net, error] -> Fetch {
  if let fake = fixtures {
    if cursor < fake.len() and fake[cursor].url == url { return Fetch(fake[cursor], cursor + 1) }
    return Fetch(reply: null, cursor:)
  }

  let headers = if accept_json {
    [{name: "User-Agent", value: "repomod"}, {name: "Accept", value: "application/json"}]
  } else {
    [{name: "User-Agent", value: "repomod"}]
  }
  let response = net.request(
    {method: "GET", url, headers, timeout: 30s, redirects: 10, max_body_bytes: 9223372036854775807},
  )
  guard let reply = response else { return Fetch(reply: null, cursor:) }
  var retry_value = null
  for header in reply.headers {
    if header.name.lower() == "retry-after" {
      retry_value = header.value
      break
    }
  }

  let body = if let Ok(value) = reply.body.utf8() { value } else { null }
  Fetch(reply: Reply(url:, status: reply.status, body:, retry_after: retry_value), cursor:)
}

## Validate one public-registry response, distinguishing absence from failure.
export pure published_document(url: Str, reply: Reply?) -> Result[Object?, Error] {
  guard let response = reply else { fail f"{url} could not be read" }
  return Ok(null) when response.status == 404
  fail f"{url} returned HTTP {response.status}" when response.status < 200 or response.status >= 300
  guard let body = response.body else { fail f"{url} could not be read" }
  let decoded = json.decode(body) ?? { |_| fail f"{url} could not be read" }
  guard let document = decoded.require(Object) else { fail f"{url} returned malformed data" }
  Ok(document)
}

pure package_url(item: Package) -> Str? {
  if item.ecosystem == "npm" {
    "https://registry.npmjs.org/" + quote(item.name, at_safe: true) + "/latest"
  } else if item.ecosystem == "pypi" {
    "https://pypi.org/pypi/" + quote(item.name) + "/json"
  } else {
    null
  }
}

pure version_url(item: Versioned) -> Str? {
  if item.ecosystem == "npm" {
    "https://registry.npmjs.org/" + quote(item.name, at_safe: true) + "/" + quote(item.version)
  } else if item.ecosystem == "pypi" {
    "https://pypi.org/pypi/" + quote(item.name) + "/" + quote(item.version) + "/json"
  } else {
    null
  }
}

## Resolve npm and PyPI source links, omitting failed requests for later retry.
export proc resolve_source_urls(
  packages: List[Package],
  fixtures: List[Reply]?,
) [net, error] -> Result[List[SourceRow], Error] {
  var result: List[SourceRow] = []
  var seen: List[Package] = []
  var cursor = 0
  for item in packages {
    continue when item in seen
    seen += [item]
    guard let url = package_url(item) else { continue }
    let fetched = request(url, fixtures, cursor, false)
    cursor = fetched.cursor
    guard let reply = fetched.reply else { continue }
    if reply.status == 404 {
      result += [SourceRow(item, [])]
      continue
    }

    continue unless reply.status >= 200 and reply.status < 300 and reply.body != null
    let links = source_urls(item.ecosystem, item.name, reply.body) ?? { |_| continue }
    result += [SourceRow(item, links)]
  }

  Ok(result)
}

# Parse delta seconds and the three standard HTTP-date representations.
proc retry_after_ms(value: Str?, wall_ms: Int) [time, error] -> Int? {
  guard let header = value else { return null }
  let text = header.trim()
  if rx"^[0-9]+$".matches(text) {
    let seconds = text.parse_int() ?? 1801
    return if seconds > 1800 { 1800001 } else { seconds * 1000 }
  }

  let modern = rx"(?i)^(?:[a-z]+,\s*)?(\d{1,2})[ -]([a-z]{3})[ -](\d{2,4})\s+(\d{2}):(\d{2}):(\d{2})\s+(GMT|UTC|UT|EST|EDT|CST|CDT|MST|MDT|PST|PDT|[+-]\d{4})$"
  let asctime = rx"(?i)^[a-z]{3}\s+([a-z]{3})\s+(\d{1,2})\s+(\d{2}):(\d{2}):(\d{2})\s+(\d{4})$"
  var day = 0
  var month_name = ""
  var year = 0
  var hour = 0
  var minute = 0
  var second = 0
  var zone = ""
  if modern.matches(text) {
    let groups = modern.captures(text)
    day = groups[1].parse_int() ?? 0
    month_name = groups[2].lower()
    year = groups[3].parse_int() ?? 0
    if groups[3].count_chars() == 2 { year += if year <= 68 { 2000 } else { 1900 } }
    hour = groups[4].parse_int() ?? 0
    minute = groups[5].parse_int() ?? 0
    second = groups[6].parse_int() ?? 0
    zone = groups[7].upper()
  } else if asctime.matches(text) {
    let groups = asctime.captures(text)
    month_name = groups[1].lower()
    day = groups[2].parse_int() ?? 0
    hour = groups[3].parse_int() ?? 0
    minute = groups[4].parse_int() ?? 0
    second = groups[5].parse_int() ?? 0
    year = groups[6].parse_int() ?? 0
  } else {
    return null
  }

  let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
  var month = 0
  for index, name in months {
    if name == month_name {
      month = index + 1
      break
    }
  }

  return null when month == 0
  # A representable clock cannot reach these dates; keep a far-future hold from becoming a short backoff.
  return 1800001 when year > 2262 or (year == 2262 and month > 4)
  return 0 when year < 1677
  var offset = 0
  if zone in ["EST", "EDT", "CST", "CDT", "MST", "MDT", "PST", "PDT"] {
    let hours: Map[Str, Int] = {EST: -5, EDT: -4, CST: -6, CDT: -5, MST: -7, MDT: -6, PST: -8, PDT: -7}
    offset = (hours.get(zone) ?? 0) * 3600
  } else if zone.starts_with("+") or zone.starts_with("-") {
    let zh = zone[1..3].parse_int() ?? 99
    let zm = zone[3..5].parse_int() ?? 99
    return null when zh > 23 or zm > 59
    offset = (zh * 3600 + zm * 60) * (if zone.starts_with("-") { -1 } else { 1 })
  }

  let epoch = time.from_calendar(year, month, day, hour:, minute:, second:, utc: zone != "") ?? { |_| return null }
  let remaining = epoch / 1000000 - offset * 1000 - wall_ms
  if remaining < 0 { 0 } else { remaining }
}

pure higher(left: Int, right: Int) -> Int { if left > right { left } else { right } }

pure rounded_seconds(ms: Int) -> Int {
  let seconds = ms / 1000
  let rest = ms % 1000
  if rest > 500 or (rest == 500 and seconds % 2 == 1) { seconds + 1 } else { seconds }
}

## Fetch a crates.io document while preserving the shared request schedule.
export proc crates_document(
  url: Str,
  pacer: Pacer,
  fixtures: List[Reply]?,
  initial_cursor: Int,
  initial_clock: Int,
  missing_404: Bool,
) [net, time, error, io] -> Result[CrateFetch, Error] {
  var state = pacer
  var cursor = initial_cursor
  var clock = initial_clock
  var waited = 0
  var backoff_ms = 2000
  while true {
    let before = if fixtures == null { time.monotonic()? } else { clock }
    let delay = state.next_ns - before
    if delay > 0 and fixtures == null { time.sleep(time.millis((delay + 999999) / 1000000)) }
    clock = if fixtures == null { time.monotonic()? } else { higher(before, state.next_ns) }
    state = Pacer(clock + 1000000000)
    let fetched = request(url, fixtures, cursor, true)
    cursor = fetched.cursor
    if fixtures == null { clock = time.monotonic()? }
    guard let reply = fetched.reply else {
      return Ok(CrateFetch(document: null, pacer: state, cursor:, clock_ns: clock, error: null))
    }
    if reply.status in [429, 503] {
      let value = retry_after_ms(reply.retry_after, if fixtures == null { time.now() } else { 0 })
      let pause = if value == null { backoff_ms } else { higher(value, 1000) }
      if value == null { backoff_ms = if backoff_ms * 2 < 60000 { backoff_ms * 2 } else { 60000 } }
      if waited + pause > 1800000 {
        return Ok(
          CrateFetch(
            document: null,
            pacer: state,
            cursor:,
            clock_ns: clock,
            error: f"crates.io kept rate limiting requests after {rounded_seconds(waited)}s of backoff",
          ),
        )
      }

      waited += pause
      io.write_stderr(f"crates.io is rate limiting; retrying in {rounded_seconds(pause)}s\n")
      state = Pacer(higher(state.next_ns, clock + pause * 1000000))
      continue
    }

    let empty: Object = {}
    if reply.status == 404 and missing_404 {
      return Ok(CrateFetch(document: empty, pacer: state, cursor:, clock_ns: clock, error: null))
    }

    if reply.status < 200 or reply.status >= 300 or reply.body == null {
      return Ok(CrateFetch(document: null, pacer: state, cursor:, clock_ns: clock, error: null))
    }

    let raw = json.decode(reply.body) ?? { |_|
      return Ok(CrateFetch(document: null, pacer: state, cursor:, clock_ns: clock, error: null))
    }
    let document = if let Ok(value) = raw.require(Object) { value } else { null }
    return Ok(CrateFetch(document:, pacer: state, cursor:, clock_ns: clock, error: null))
  }
}

pure unique_sorted(names: List[Str]) -> List[Str] { set.from(names).to_list() |> sort |> collect() }

pure normalized(name: Str) -> Str { casefold.fold(name.replace("_", with: "-")) }

## Resolve public crates in 50-name batches, returning failed batches as absent rows.
export proc resolve_crates(
  names: List[Str],
  pacer: Pacer,
  fixtures: List[Reply]?,
) [net, time, error, io] -> Result[CrateOutcome, Error] {
  let unique = unique_sorted(names)
  var rows: List[CrateRow] = []
  var state = pacer
  var cursor = 0
  var clock = 0
  var offset = 0
  while offset < unique.len() {
    let end = if offset + 50 < unique.len() { offset + 50 } else { unique.len() }
    let batch = unique[offset..end]
    let url = api + "?per_page=50" + ["&ids%5B%5D=" + quote(name).replace("%20", with: "+") for name in batch].join("")
    let fetched = crates_document(url, state, fixtures, cursor, clock, false)?
    state = fetched.pacer
    cursor = fetched.cursor
    clock = fetched.clock_ns
    if fetched.error != null { return Ok(CrateOutcome(rows:, pacer: state, error: fetched.error)) }
    let doc = fetched.document ?? {}
    guard let crates = field(doc, "crates").require(List[Any]) else {
      offset = end
      continue
    }
    var listed: Map[Str, Object] = {}
    for item in crates {
      guard let row = item.require(Object) else { continue }
      let id = if "id" in row { python_scalar(field(row, "id")) } else { "" }
      listed = listed.set(normalized(id), row)
    }

    for name in batch {
      if let Ok(row) = listed.get(normalized(name)) {
        let latest = if let value = nonempty(field(row, "max_stable_version")) {
          value
        } else {
          nonempty(field(row, "max_version"))
        }
        rows += [
          CrateRow(
            name:,
            record: CrateRecord(latest:, urls: url_candidates([field(row, "repository"), field(row, "homepage")])),
          ),
        ]
      } else {
        rows += [CrateRow(name:, record: null)]
      }
    }

    offset = end
  }

  Ok(CrateOutcome(rows:, pacer: state, error: null))
}

pure version_less(left: Versioned, right: Versioned) -> Bool {
  guard left.ecosystem == right.ecosystem else { return left.ecosystem < right.ecosystem }
  return left.name < right.name when left.name != right.name
  left.version < right.version
}

pure ordered_versions(values: List[Versioned]) -> List[Versioned] {
  var result: List[Versioned] = []
  for item in values {
    continue when item in result
    var index = 0
    while index < result.len() and ! version_less(item, result[index]) { index += 1 }
    result = [@result[..index], item, @result[index..]]
  }

  result
}

## Resolve npm, PyPI and crates.io sizes; pass the returned pacer to subsequent calls.
export proc resolve_sizes(
  packages: List[Versioned],
  pacer: Pacer,
  fixtures: List[Reply]?,
) [net, time, error, io] -> Result[SizeOutcome, Error] {
  let unique = ordered_versions(packages)
  var rows: List[SizeRow] = []
  var state = pacer
  var cursor = 0
  var clock = 0
  for item in unique {
    guard let url = version_url(item) else { continue }
    let fetched = request(url, fixtures, cursor, false)
    cursor = fetched.cursor
    guard let reply = fetched.reply else { continue }
    if reply.status == 404 {
      let empty: Object = {}
      let size = if item.ecosystem == "npm" { catalog.npm_size(empty, item.version) } else { catalog.pypi_size(empty) }
      rows += [SizeRow(package: item, size:)]
      continue
    }

    continue unless reply.status >= 200 and reply.status < 300 and reply.body != null
    let raw = json.decode(reply.body) ?? { |_| continue }
    guard let doc = raw.require(Object) else { continue }
    let size = if item.ecosystem == "npm" { catalog.npm_size(doc, item.version) } else { catalog.pypi_size(doc) }
    rows += [SizeRow(package: item, size:)]
  }

  let names = unique_sorted([item.name for item in unique if item.ecosystem == "crates"])
  for name in names {
    let url = api + "/" + quote(name) + "/versions"
    let fetched = crates_document(url, state, fixtures, cursor, clock, true)?
    state = fetched.pacer
    cursor = fetched.cursor
    clock = fetched.clock_ns
    break when fetched.error != null
    guard let doc = fetched.document else { continue }
    let versions = field(doc, "versions").require(List[Any]) ?? []
    for item in unique {
      if item.ecosystem == "crates" and item.name == name {
        rows += [SizeRow(package: item, size: catalog.crate_size(versions, item.version))]
      }
    }
  }

  Ok(SizeOutcome(rows:, pacer: state))
}
