##! Dependency enrichment cache fixtures.
use dependency_enrichment as enrich
use fleet.intent

pure obj(source: Str) -> intent.Object { codec.decode("json", source)?.require()? }

test freshness_and_legacy_rustsec {
  assert enrich.is_fresh({fetched_at: 1000, vulns: []}, 1000.0)
  assert ! enrich.is_fresh({fetched_at: 1000, vulns: []}, 87400.0)
  assert ! enrich.is_fresh({fetched_at: true, vulns: []}, 1000.0)
  assert ! enrich.is_fresh({fetched_at: 1000, vulns: [], vuln_error: "oops"}, 1000.0)
  assert ! enrich.is_fresh({fetched_at: 1000, vulns: [{id: "RUSTSEC-1"}]}, 1000.0)
  assert enrich.is_fresh({fetched_at: 1000, vulns: [{id: "RUSTSEC-1", affected: null}]}, 1000.0)
}

test cached_sizes [error] {
  assert enrich.cached_size(null) == null
  assert enrich.cached_size(obj("{\"size\":{\"bytes\":true,\"kind\":\"crate\"}}")) == null
  assert enrich.cached_size(obj("{\"size\":{\"bytes\":\"10\",\"kind\":\"crate\"}}")) == null
  assert enrich.cached_size(obj("{\"size\":{\"bytes\":5}}")) == null
  guard let size = enrich.cached_size(
    obj("{\"size\":{\"bytes\":null,\"kind\":\"unpacked\",\"files\":2,\"os\":[\"linux\",1],\"cpu\":[],\"libc\":false}}"),
  ) else { fail "missing size" }
  assert size.bytes == null and size.kind == "unpacked" and size.files == 2
  assert size.os == ["linux"] and size.cpu == [] and size.libc == null
  assert enrich.size_dict(size) == obj(
    "{\"bytes\":null,\"kind\":\"unpacked\",\"files\":2,\"os\":[\"linux\"],\"cpu\":[]}",
  )
  assert enrich.needs_size("npm", obj("{\"size\":{\"bytes\":1}}"))
  assert ! enrich.needs_size("npm", obj("{\"size\":{\"os\":null}}"))
  assert ! enrich.needs_size("crates", obj("{\"size\":{}}"))
}

test malformed_cache_and_round_trip [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let file = root / "cache.json"
  assert (enrich.load_cache(file)?).results.is_empty()
  file.write_atomic("[")
  assert (enrich.load_cache(file)?).results.is_empty()
  file.write_atomic(
    "{\"fetched_at\":true,\"results\":{\"good\":{\"x\":1},\"bad\":3},\"sources\":{\"a\":[\"url\",7],\"b\":0},\"mirror\":{\"cargo\":{\"url\":\"u\",\"fetched_at\":true,\"packages\":{\"foo\":[\"1\",false],\"bad\":3}},\"other\":{}}}",
  )
  let cached = enrich.load_cache(file)?
  assert cached.fetched_at == null and cached.results.len() == 1
  assert cached.sources["a"] == ["url"] and cached.sources.len() == 1
  assert cached.mirror["cargo"].fetched_at == 1.0
  assert cached.mirror["cargo"].packages["foo"] == ["1"]
  enrich.write_cache(file, {z: "é", a: [1, 2], mirror: enrich.mirror_dict(cached.mirror)})
  let source = file.read_text()?
  assert source.starts_with("{\n \"a\": [\n  1,\n  2\n ],\n")
  assert "é" in source and source.ends_with("\n")
}

test report_text {
  let cache = enrich.Enrichment(path: p"/cache", fetched_at: null, results: {}, sources: {}, mirror: {})
  let report = enrich.EnrichReport(
    cache:,
    fetched: 1,
    checked: 2,
    stale: 3,
    not_checked: 4,
    vulnerable: 5,
    total: 6,
    sources_fetched: 7,
    sizes_fetched: 8,
    errors: ["one", "two"],
  )
  assert enrich.summary_text(report) == "2 checked, 3 stale, 4 not checked, 5 vulnerable of 6 instances; fetched 1 entries, 7 source URLs and 8 package sizes to /cache; one; two"
}

test cache_rejects_bad_root_and_propagates_io [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let file = root / "cache"
  file.write_atomic("{\"results\":[],\"fetched_at\":42}")
  let bad = enrich.load_cache(file)?
  assert bad.fetched_at == null and bad.mirror.is_empty()
  file.write_atomic(b"\xff")
  assert (enrich.load_cache(file)?).results.is_empty()
  file.write_atomic("{\"results\":{},\"results\":{\"bad\":{}}}")
  assert (enrich.load_cache(file)?).results.is_empty()
  assert enrich.load_cache(root) is Err(_)
}

test numeric_timestamps_and_truthiness [error] {
  assert enrich.is_fresh(obj("{\"fetched_at\":1000.5,\"vulns\":[],\"vuln_error\":[]}"), 1001.0)
  assert ! enrich.is_fresh(obj("{\"fetched_at\":1000,\"vulns\":[],\"vuln_error\":[1]}"), 1001.0)
  assert enrich.is_fresh(obj("{\"fetched_at\":1001,\"vulns\":[]}"), 1000.0)
}
