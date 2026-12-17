##! OSV payload validation and offline cache resolution.
use audit_vulns as vulns

type Object = Map[Str, Any]

pure candidate(name: Str, version = "1.0.0", ecosystem = "pypi") -> vulns.Candidate {
  vulns.Candidate(ecosystem:, name:, locked: version)
}

test validation_rejects_incomplete_evidence {
  let bad: List[Any] = [
    null,
    {},
    {results: []},
    {results: [{}, {}]},
    {results: [null]},
    {results: [{vulns: null}]},
    {results: [{vulns: [null]}]},
    {results: [{vulns: [{}]}]},
    {results: [{error: "failed"}]},
    {results: [{next_page_token: "more"}]},
  ]
  for payload in bad { assert vulns.batch_payload(payload, 1) is Err(_) }
  let valid = vulns.batch_payload({results: [{vulns: [{id: "OSV-1"}]}]}, 1)?
  assert valid.len() == 1 and valid[0].len() == 1
  assert vulns.batch_payload({results: [{}]}, 1)?[0].is_empty()
}

test cache_hits_stale_and_refresh [net, error] {
  let cache: Object = {osv: {"pypi:demo:1.0.0": {vulns: [{id: "OLD"}], fetched_at: 1.0}}}
  let input = [candidate("Demo")]
  let offline = vulns.resolve(input, true, true, cache, 100000.0, null)?
  assert offline.results.len() == 1 and offline.results[0].advisories[0].get("id")? is "OLD" and offline.cache == cache
  let fresh = vulns.resolve(input, false, false, cache, 10.0, [])?
  assert fresh.results[0].advisories[0].get("id")? is "OLD" and fresh.cache == cache
  let observed: List[Any] = [[{id: "NEW"}]]
  let updated = vulns.resolve(input, false, true, cache, 100000.0, observed)?
  assert updated.results[0].advisories[0].get("id")? is "NEW"
  let table = updated.cache.get("osv")?.require(Object)?
  let entry = table.get("pypi:demo:1.0.0")?.require(Object)?
  assert entry.get("fetched_at")? is 100000.0
  assert cache.get("osv")?.require(Object)?.get("pypi:demo:1.0.0")?.require(Object)?.get("fetched_at")? is 1.0
}

test unique_identity_and_missing_offline [net, error] {
  let input = [
    candidate("demo"),
    candidate("demo"),
    candidate("demo", version: "2"),
    candidate("ignored", ecosystem: "unknown"),
  ]
  let cache: Object = {}
  let empty = vulns.resolve(input, true, false, cache, 50.0, null)?
  assert empty.results.is_empty() and empty.cache == cache
  let observed: List[Any] = [[{id: "A"}], [{id: "B"}]]
  let result = vulns.resolve(input, false, false, cache, 50.0, observed)?
  assert result.results.len() == 2 and result.results[0].candidate.locked == "1.0.0" and result.results[1].candidate.locked == "2"
}

test malformed_observations_are_atomic [net, error] {
  let cache: Object = {osv: {"pypi:demo:1.0.0": {vulns: [{id: "OLD"}], fetched_at: 1.0}}}
  let before = cache
  let missing = []
  assert vulns.resolve([candidate("demo")], false, true, cache, 100000.0, missing) is Err(_)
  let invalid: List[Any] = [[{}]]
  assert vulns.resolve([candidate("demo")], false, true, cache, 100000.0, invalid) is Err(_)
  assert cache == before
}

test informational_and_rustsec_detail {
  let summary: Object = {id: "RUSTSEC-2026-0441"}
  let info: Object = {id: "RUSTSEC-2026-0441", affected: [{database_specific: {informational: "unmaintained"}}]}
  let security: Object = {id: "RUSTSEC-2026-0441", affected: [{database_specific: {informational: null}}]}
  assert vulns.classify(summary, info)? == info and vulns.informational(info)
  assert vulns.classify(summary, security)? == security and ! vulns.informational(security)
  assert vulns.classify(summary, null) is Err(_)
  assert vulns.classify(summary, {id: "OTHER", affected: []}) is Err(_)
  assert ! vulns.informational({id: "x", affected: []})
}

test offline_filters_informational [net, error] {
  let cache: Object = {
    osv: {
      "crates:demo:1.0.0": {
        vulns: [
          {
            id: "X",
            affected: [
              {
                database_specific: {
                  informational: true,
                },
              },
            ],
          },
          {
            id: "Y",
          },
        ],
        fetched_at: 1.0,
      },
    },
  }
  let result = vulns.resolve([candidate("demo", ecosystem: "crates")], true, false, cache, 100000.0, null)?
  assert result.results.len() == 1 and result.results[0].advisories.len() == 1
  assert result.results[0].advisories[0].get("id")? is "Y" and result.cache == cache
}

test expiry_boundary_and_invalid_cached_evidence [net, error] {
  let stored: Object = {osv: {"pypi:demo:1.0.0": {vulns: [{id: "OLD"}], fetched_at: 1000.0}}}
  let observed: List[Any] = [[{id: "NEW"}]]
  let fresh = vulns.resolve([candidate("demo")], false, false, stored, 87399.0, [])?
  assert fresh.results[0].advisories[0].get("id")? is "OLD"
  let expired = vulns.resolve([candidate("demo")], false, false, stored, 87400.0, observed)?
  assert expired.results[0].advisories[0].get("id")? is "NEW"
  let bad: Object = {osv: {"pypi:demo:1.0.0": {vulns: [{}], fetched_at: 1.0}}}
  assert vulns.resolve([candidate("demo")], true, false, bad, 100.0, null) is Err(_)
  assert bad.get("osv")?.require(Object)?.get("pypi:demo:1.0.0")?.require(Object)?.get("fetched_at")? is 1.0
}

test empty_batch_and_offline_rustsec_summary [net, error] {
  assert vulns.query_batch([])?.is_empty()
  let cache: Object = {osv: {"crates:demo:1.0.0": {vulns: [{id: "RUSTSEC-2026-1234"}], fetched_at: 1.0}}}
  let result = vulns.resolve([candidate("demo", ecosystem: "crates")], true, false, cache, 100000.0, null)?
  assert result.results[0].advisories[0].get("id")? is "RUSTSEC-2026-1234" and result.cache == cache
}
