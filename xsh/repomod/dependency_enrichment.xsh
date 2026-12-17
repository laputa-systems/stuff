##! Read and serialize the dependency enrichment cache.
use audit_catalog as audit
use fleet.intent
use repomod.loc

## Versions served by a registry mirror at a point in time.
export type MirrorCatalog = {url: Str, fetched_at: Float, packages: Map[Str, List[Str]]}

## Cached dependency observations.
export type Enrichment = {
  path: Path,
  fetched_at: Float?,
  results: Map[Str, intent.Object],
  sources: Map[Str, List[Str]],
  mirror: Map[Str, MirrorCatalog],
}

## Counts and errors from enrichment.
export type EnrichReport = {
  cache: Enrichment,
  fetched: Int,
  checked: Int,
  stale: Int,
  not_checked: Int,
  vulnerable: Int,
  total: Int,
  sources_fetched: Int,
  sizes_fetched: Int,
  errors: List[Str],
}

pure object(value: Any) -> intent.Object { value.require(intent.Object) ?? {} }

pure field(value: intent.Object, key: Str) -> Any { intent.field(value, key) }

pure number(value: Any, boolean = false) -> Float? {
  if let Ok(n) = value.require(Float) { return n }
  if let Ok(n) = value.require(Int) { return f"{n}" as Float }
  if boolean {
    if let Ok(b) = value.require(Bool) { return if b { 1.0 } else { 0.0 } }
  }

  null
}

pure names(value: Any) -> List[Str]? {
  guard let entries = value.require(List[Any]) else { return null }
  collect { for entry in entries { if let Ok(s) = entry.require(Str) { yield s } } }
}

pure maybe_int(value: Any) -> Int? { if let Ok(v) = value.require(Int) { v } else { null } }

pure maybe_str(value: Any) -> Str? { if let Ok(v) = value.require(Str) { v } else { null } }

pure blank(path: Path) -> Enrichment { {path, fetched_at: null, results: {}, sources: {}, mirror: {}} }

## Read supported mirror records, ignoring malformed ecosystems and package values.
export pure mirror(value: Any) -> Map[Str, MirrorCatalog] {
  let raw = object(value)
  var result: Map[Str, MirrorCatalog] = {}
  for ecosystem in ["cargo", "npm", "pypi"] {
    let entry = object(field(raw, ecosystem))
    guard let url = field(entry, "url").require(Str) else { continue }
    guard let time = number(field(entry, "fetched_at"), true) else { continue }
    guard let packages = field(entry, "packages").require(intent.Object) else { continue }
    var filtered: Map[Str, List[Str]] = {}
    for name in packages.keys() {
      if let versions = names(field(packages, name)) { filtered = filtered.set(name, versions) }
    }

    result = result.set(ecosystem, {url, fetched_at: time, packages: filtered})
  }

  result
}

## Load an explicit cache path; malformed or missing data is an empty cache.
export proc load_cache(path: Path) -> Result[Enrichment, Error] {
  let read = path.read_bytes()
  if let Err(problem) = read {
    return Ok(blank(path)) when problem is NotFound
    return Err(problem)
  }

  let data = read?
  guard let source = data.utf8() else { return Ok(blank(path)) }
  guard let parsed = codec.decode("json", source) else { return Ok(blank(path)) }
  guard let document = parsed.require(intent.Object) else { return Ok(blank(path)) }
  guard let raw_results = field(document, "results").require(intent.Object) else { return Ok(blank(path)) }
  var results: Map[Str, intent.Object] = {}
  for key in raw_results.keys() {
    if let Ok(entry) = field(raw_results, key).require(intent.Object) { results = results.set(key, entry) }
  }

  let raw_sources = object(field(document, "sources"))
  var sources: Map[Str, List[Str]] = {}
  for key in raw_sources.keys() {
    if let urls = names(field(raw_sources, key)) { sources = sources.set(key, urls) }
  }

  Ok(
    {path, fetched_at: number(field(document, "fetched_at")), results, sources, mirror: mirror(field(document, "mirror"))},
  )
}

## Convert mirror records into their JSON representation.
export pure mirror_dict(catalogs: Map[Str, MirrorCatalog]) -> intent.Object {
  var result: intent.Object = {}
  for key in catalogs.keys() {
    let catalog = catalogs[key]
    result = result.set(key, {url: catalog.url, fetched_at: catalog.fetched_at, packages: catalog.packages})
  }

  result
}

## Decode a cached package size, retaining unknown sizes and platform lists.
export pure cached_size(entry: intent.Object?) -> audit.PackageSize? {
  guard let value = entry else { return null }
  guard let size = field(value, "size").require(intent.Object) else { return null }
  guard let kind = field(size, "kind").require(Str) else { return null }
  let raw_bytes = field(size, "bytes")
  let size_bytes = maybe_int(raw_bytes)
  return null unless raw_bytes == null or size_bytes != null
  {
    bytes: size_bytes,
    kind,
    files: maybe_int(field(size, "files")),
    platform: maybe_str(field(size, "platform")),
    os: names(field(size, "os")),
    cpu: names(field(size, "cpu")),
    libc: names(field(size, "libc")),
  }
}

## Encode a package size without null optional attributes.
export pure size_dict(size: audit.PackageSize) -> intent.Object {
  var result: intent.Object = {bytes: size.bytes, kind: size.kind}
  if let value = size.files { result = result.set("files", value) }
  if let value = size.platform { result = result.set("platform", value) }
  if let value = size.os { result = result.set("os", value) }
  if let value = size.cpu { result = result.set("cpu", value) }
  if let value = size.libc { result = result.set("libc", value) }
  result
}

## Decide whether the old cache requires a size lookup.
export pure needs_size(ecosystem: Str, entry: intent.Object?) -> Bool {
  guard let value = entry else { return true }
  guard let size = field(value, "size").require(intent.Object) else { return true }
  ecosystem == "npm" and "os" not in size
}

pure truthy(value: Any) -> Bool {
  guard value != null else { return false }
  if let Ok(b) = value.require(Bool) { return b }
  if let Ok(n) = value.require(Int) { return n != 0 }
  if let Ok(n) = value.require(Float) { return n != 0.0 }
  if let Ok(s) = value.require(Str) { return ! s.is_empty() }
  if let Ok(a) = value.require(List[Any]) { return ! a.is_empty() }
  if let Ok(o) = value.require(intent.Object) { return ! o.is_empty() }
  true
}

## Check vulnerability coverage and the one-day freshness window.
export pure is_fresh(entry: intent.Object, now: Float) -> Bool {
  return false when truthy(field(entry, "vuln_error"))
  guard let vulns = field(entry, "vulns").require(List[Any]) else { return false }
  for item in vulns {
    let data = object(item)
    if let Ok(id) = field(data, "id").require(Str) {
      return false when id.starts_with("RUSTSEC-") and "affected" not in data
    }
  }

  guard let time = number(field(entry, "fetched_at")) else { return false }
  now - time < 86400.0
}

## Atomically write a sorted, indented UTF-8 cache document.
export proc write_cache(path: Path, document: intent.Object) -> Result[Unit, Error] {
  path.parent().mkdir()
  path.write_atomic(loc.render(document, 0, true)? + "\n")
  Ok(())
}

## Format the user-visible enrichment report.
export pure summary_text(report: EnrichReport) -> Str {
  let base = f"{report.checked} checked, {report.stale} stale, {report.not_checked} not checked, {report.vulnerable} vulnerable of {report.total} instances; fetched {report.fetched} entries, {report.sources_fetched} source URLs and {report.sizes_fetched} package sizes to {report.cache.path}"
  if report.errors.is_empty() { base } else { base + "; " + report.errors.join("; ") }
}

## Preserve the CLI response separately from the on-disk cache format.
export pure report_document(value: EnrichReport) -> intent.Object {
  {
    fetched: value.fetched,
    checked: value.checked,
    stale: value.stale,
    not_checked: value.not_checked,
    vulnerable: value.vulnerable,
    total: value.total,
    sources_fetched: value.sources_fetched,
    sizes_fetched: value.sizes_fetched,
    cache: f"{value.cache.path}",
    fetched_at: value.cache.fetched_at,
    results: value.cache.results,
    errors: value.errors,
  }
}

## Partial observations remain useful even when a lookup failed.
export pure exit_status(value: EnrichReport) -> Int { if value.errors.is_empty() { 0 } else { 2 } }
