##! OSV vulnerability lookup, validation, filtering and cache updates.
use audit_cache as cache_helper
use casefold

type Object = Map[Str, Any]

## A locked package identity sent to OSV.
export type Candidate = {ecosystem: Str, name: Str, locked: Str}

## Advisories associated with one original package identity.
export type Row = {candidate: Candidate, advisories: List[Object]}

## Resolved advisory rows and the updated audit cache.
export type Resolution = {results: List[Row], cache: Object}

pure field(data: Object, name: Str) -> Any { data.get(name) ?? null }

pure ecosystem(name: Str) -> Str? {
  if name == "pypi" {
    "PyPI"
  } else if name == "npm" {
    "npm"
  } else if name == "crates" {
    "crates.io"
  } else if name == "go" {
    "Go"
  } else {
    null
  }
}

pure key(item: Candidate) -> Str { f"{item.ecosystem}:{casefold.fold(item.name)}:{item.locked}" }

pure same(left: Candidate, right: Candidate) -> Bool {
  left.ecosystem == right.ecosystem and left.name == right.name and left.locked == right.locked
}

## Validate an OSV advisory array and require a nonempty ID in every item.
export pure validated(raw: Any) -> Result[List[Object], Error] {
  guard let rows = raw.require(List[Any]) else { fail "OSV returned malformed vulnerability data" }
  let result: List[Object] = collect {
    for item in rows {
      guard let row = item.require(Object) else { fail "OSV returned malformed vulnerability data" }
      let identifier = field(row, "id").require(Str) ?? ""
      fail "OSV returned malformed vulnerability data" when identifier == ""
      yield row
    }
  }
  Ok(result)
}

## Validate one complete OSV querybatch response before accepting its evidence.
export pure batch_payload(payload: Any, count: Int) -> Result[List[List[Object]], Error] {
  let doc = payload.require(Object) ?? {}
  guard let entries = field(doc, "results").require(List[Any]) else {
    fail "OSV returned an unexpected number of results"
  }
  fail "OSV returned an unexpected number of results" unless entries.len() == count
  var result: List[List[Object]] = []
  for raw in entries {
    guard let entry = raw.require(Object) else { fail "OSV returned an incomplete or malformed result" }
    fail "OSV returned an incomplete or malformed result" when truthy(field(entry, "next_page_token")) or "error" in entry
    let vulns: Any = if "vulns" in entry { field(entry, "vulns") } else { [] }
    result += [validated(vulns)?]
  }

  Ok(result)
}

pure truthy(value: Any) -> Bool {
  return false when value == null or value is false
  if let Ok(text) = value.require(Str) { return text != "" }
  if let Ok(number) = value.require(Int) { return number != 0 }
  if let Ok(number) = value.require(Float) { return number != 0.0 }
  if let Ok(rows) = value.require(List[Any]) { return ! rows.is_empty() }
  if let Ok(rows) = value.require(Object) { return ! rows.is_empty() }
  true
}

## Whether every affected entry marks this advisory as informational.
export pure informational(advisory: Object) -> Bool {
  guard let affected = field(advisory, "affected").require(List[Any]) else { return false }
  return false when affected.is_empty()
  for raw in affected {
    guard let entry = raw.require(Object) else { return false }
    guard let specific = field(entry, "database_specific").require(Object) else { return false }
    return false unless truthy(field(specific, "informational"))
  }

  true
}

## Validate a fetched RustSec detail document against its summary ID.
export pure classify(advisory: Object, detail: Any) -> Result[Object, Error] {
  let identifier = field(advisory, "id").require(Str) ?? ""
  return Ok(advisory) unless identifier.starts_with("RUSTSEC-") and "affected" not in advisory
  let row = detail.require(Object) ?? {}
  fail f"could not classify OSV advisory {identifier}" unless field(row, "id") == identifier and field(row, "affected") is List[Any]
  Ok(row)
}

pure encoded(value: Str) -> Str {
  let raw = bytes.from_text(value)
  let hex = "0123456789ABCDEF"
  var result = ""
  for i in range(raw.len()) {
    let c = raw.byte_at(i) ?? 0
    if (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c in [45, 46, 95, 126] {
      result += raw[i..i + 1] as Str
    } else {
      result += "%" + hex[c / 16..c / 16 + 1] + hex[c % 16..c % 16 + 1]
    }
  }

  result
}

## Query OSV in batches of at most 100 package versions.
export proc query_batch(queries: List[Object]) [net, error] -> Result[List[List[Object]], Error] {
  var offset = 0
  let result: List[List[Object]] = collect {
    while offset < queries.len() {
      let end = if offset + 100 < queries.len() { offset + 100 } else { queries.len() }
      let batch = queries[offset..end]
      let payload = codec.encode("json", {queries: batch}) ?? { |_| fail "OSV request failed" }
      let reply = net.request({
        method: "POST",
        url: "https://api.osv.dev/v1/querybatch",
        headers: [{name: "Content-Type", value: "application/json"}, {name: "User-Agent", value: "repomod"}],
        body_text: payload,
        timeout: 30s,
        fail_status: true,
        redirects: 10,
        max_body_bytes: 67108864,
      }) ?? { |_| fail "OSV request failed" }
      let body = reply.body.utf8() ?? { |_| fail "OSV request failed" }
      let response = json.decode(body) ?? { |_| fail "OSV request failed" }
      yield @batch_payload(response, batch.len())?
      offset = end
    }
  }
  Ok(result)
}

proc complete(advisory: Object) [net, error] -> Result[Object, Error] {
  let identifier = field(advisory, "id").require(Str) ?? ""
  return Ok(advisory) unless identifier.starts_with("RUSTSEC-") and "affected" not in advisory
  let url = "https://api.osv.dev/v1/vulns/" + encoded(identifier)
  let response = net.request({
    method: "GET",
    url,
    headers: [{name: "User-Agent", value: "repomod"}],
    timeout: 30s,
    fail_status: true,
    redirects: 10,
    max_body_bytes: 67108864,
  }) ?? { |_| fail f"could not classify OSV advisory {identifier}" }
  let body = response.body.utf8() ?? { |_| fail f"could not classify OSV advisory {identifier}" }
  let detail = json.decode(body) ?? { |_| fail f"could not classify OSV advisory {identifier}" }
  classify(advisory, detail)
}

## Resolve candidates from cache and OSV; supplied observations replace the network fetcher.
export proc resolve(
  candidates: List[Candidate],
  offline: Bool,
  refresh: Bool,
  cache: Object,
  now: Float,
  observations: List[Any]?,
) [net, error] -> Result[Resolution, Error] {
  let original = field(cache, "osv").require(Object) ?? {}
  var seen: List[Candidate] = []
  var results: List[Row] = []
  var queries: List[Object] = []
  var order: List[Candidate] = []
  var updates: Object = {}
  for item in candidates {
    guard let osv_ecosystem = ecosystem(item.ecosystem) else { continue }
    continue unless [prior for prior in seen if same(prior, item)].is_empty()
    seen += [item]
    let entry = field(original, key(item)).require(Object) ?? {}
    let vulns = field(entry, "vulns")
    if vulns is List[Any] and (offline or (! refresh and cache_helper.fresh(field(entry, "fetched_at"), now))) {
      results += [Row(item, validated(vulns)?)]
    } else if ! offline {
      queries += [{package: {name: item.name, ecosystem: osv_ecosystem}, version: item.locked}]
      order += [item]
    }
  }

  if ! queries.is_empty() {
    let values: List[Any] = if observations == null { [row for row in query_batch(queries)?] } else { observations }
    fail "OSV returned an unexpected number of results" unless values.len() == order.len()
    for index, raw in values {
      let vulns = validated(raw)?
      let item = order[index]
      results += [Row(item, vulns)]
      updates = updates.set(key(item), {vulns, fetched_at: now})
    }
  }

  let filtered: List[Row] = collect {
    for row in results {
      var advisories = row.advisories
      if ! offline and observations == null {
        var detailed: List[Object] = [complete(advisory)? for advisory in advisories]
        advisories = detailed
        let cache_key = key(row.candidate)
        let entry = (updates.get(cache_key) ?? original.get(cache_key) ?? null).require(Object) ?? {}
        if ! entry.is_empty() { updates = updates.set(cache_key, entry.set("vulns", advisories)) }
      }

      yield Row(row.candidate, [advisory for advisory in advisories if ! informational(advisory)])
    }
  }
  var updated_cache = cache
  if ! updates.is_empty() {
    var osv = original
    for entry in updates { osv = osv.set(entry.key, entry.value) }
    updated_cache = cache.set("osv", osv)
  }

  Ok(Resolution(filtered, updated_cache))
}
