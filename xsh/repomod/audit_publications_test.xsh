##! Offline publication lookup and pacing fixtures.
use audit_publications as pubs

pure reply(url: Str, status: Int, body: Str? = null, retry_after: Str? = null) -> pubs.Reply {
  pubs.Reply(url:, status:, body:, retry_after:)
}

pure version(ecosystem: Str, name: Str, value: Str) -> pubs.Versioned {
  pubs.Versioned(ecosystem:, name:, version: value)
}

test source_urls_and_failures [net, error] {
  let packages = [
    pubs.Package(ecosystem: "npm", name: "@scope/pkg"),
    pubs.Package(ecosystem: "pypi", name: "demo"),
    pubs.Package(ecosystem: "npm", name: "gone"),
    pubs.Package(ecosystem: "npm", name: "flaky"),
    pubs.Package(ecosystem: "unknown", name: "x"),
  ]
  let fake = [
    reply(
      "https://registry.npmjs.org/@scope%2Fpkg/latest",
      200,
      "{\"repository\":{\"url\":\" https://example.org/r \"},\"homepage\":\"https://example.org/r\"}",
    ),
    reply(
      "https://pypi.org/pypi/demo/json",
      200,
      "{\"info\":{\"project_urls\":{\"Z\":\"https://z\",\"A\":\"https://a\"},\"home_page\":\"https://z\"}}",
    ),
    reply("https://registry.npmjs.org/gone/latest", 404),
    reply("https://registry.npmjs.org/flaky/latest", 503),
  ]
  let result = pubs.resolve_source_urls(packages, fake)?
  assert result.len() == 3
  assert result[0].urls == ["https://example.org/r"] and result[1].urls == ["https://z", "https://a"] and result[2].urls.is_empty()
  assert pubs.source_urls("pypi", "bad", "{\"info\":null}") is Err(_)
}

test crates_batch_and_pacer [net, time, error, io] {
  let url = "https://crates.io/api/v1/crates?per_page=50&ids%5B%5D=missing&ids%5B%5D=serde"
  let fake = [
    reply(url, 429, retry_after: "3"),
    reply(
      url,
      200,
      "{\"crates\":[{\"id\":\"serde\",\"max_version\":\"2\",\"max_stable_version\":\"1\",\"repository\":\"https://repo\",\"homepage\":\"https://repo\"}]}",
    ),
  ]
  let result = pubs.resolve_crates(["serde", "missing", "serde"], pubs.Pacer(0), fake)?
  assert result.error == null and result.rows.len() == 2 and result.rows[0].name == "missing" and result.rows[0].record == null
  guard let record = result.rows[1].record else { fail "missing serde" }
  assert record.latest == "1" and record.urls == ["https://repo"]
  assert result.pacer.next_ns == 4000000000
  let second_url = "https://crates.io/api/v1/crates?per_page=50&ids%5B%5D=another"
  let second = pubs.resolve_crates(["another"], result.pacer, [reply(second_url, 200, "{\"crates\":[]}")])?
  assert second.pacer.next_ns == 5000000000
}

test throttle_budget_and_http_date [net, time, error, io] {
  let url = "https://crates.io/api/v1/crates?per_page=50&ids%5B%5D=serde"
  let fake = [reply(url, 429, retry_after: "60") for _ in range(31)]
  let result = pubs.resolve_crates(["serde"], pubs.Pacer(0), fake)?
  assert result.rows.is_empty() and result.error == "crates.io kept rate limiting requests after 1800s of backoff"
  let date = [reply(url, 503, retry_after: "Thu, 01 Jan 1970 00:00:03 GMT"), reply(url, 200, "{\"crates\":[]}")]
  let second = pubs.resolve_crates(["serde"], pubs.Pacer(0), date)?
  assert second.error == null and second.pacer.next_ns == 4000000000 and second.rows[0].record == null
}

test resolve_sizes_and_failure_omission [net, time, error, io] {
  let packages = [
    version("npm", "@scope/pkg", "1.0.0"),
    version("npm", "gone", "1.0.0"),
    version("pypi", "requests", "2.0.0"),
    version("crates", "serde", "1.0.0"),
    version("crates", "serde", "1.1.0"),
    version("crates", "lost", "1.0.0"),
    version("golang", "example.com/mod", "v1.0.0"),
  ]
  let fake = [
    reply("https://registry.npmjs.org/@scope%2Fpkg/1.0.0", 200, "{\"dist\":{\"unpackedSize\":500,\"fileCount\":3}}"),
    reply("https://registry.npmjs.org/gone/1.0.0", 404),
    reply(
      "https://pypi.org/pypi/requests/2.0.0/json",
      200,
      "{\"urls\":[{\"filename\":\"r-2-py3-none-any.whl\",\"size\":70,\"packagetype\":\"bdist_wheel\"}]}",
    ),
    reply("https://crates.io/api/v1/crates/lost/versions", 404),
    reply(
      "https://crates.io/api/v1/crates/serde/versions",
      200,
      "{\"versions\":[{\"num\":\"1.0.0\",\"crate_size\":80},{\"num\":\"1.1.0\",\"crate_size\":90}]}",
    ),
  ]
  let found = pubs.resolve_sizes(packages, pubs.Pacer(0), fake)?
  assert found.rows.len() == 6
  assert found.rows[0].size.bytes == 500 and found.rows[1].size.bytes == null
  assert found.rows[2].size.bytes == 70 and found.rows[2].size.platform == "any"
  assert found.rows[3].package.name == "lost" and found.rows[3].size.bytes == null
  assert found.rows[4].size.bytes == 80 and found.rows[5].size.bytes == 90
  assert found.pacer.next_ns == 2000000000
}

test failed_lookups_and_exponential_backoff [net, time, error, io] {
  let packages = [version("npm", "flaky", "1"), version("npm", "fine", "1"), version("crates", "serde", "1")]
  let fake = [
    reply("https://registry.npmjs.org/fine/1", 200, "{\"dist\":{\"unpackedSize\":10}}"),
    reply("https://registry.npmjs.org/flaky/1", 503),
    reply("https://crates.io/api/v1/crates/serde/versions", 500),
  ]
  let result = pubs.resolve_sizes(packages, pubs.Pacer(0), fake)?
  assert result.rows.len() == 1 and result.rows[0].package.name == "fine" and result.rows[0].size.bytes == 10
  let url = "https://crates.io/api/v1/crates?per_page=50&ids%5B%5D=serde"
  let backoffs = [reply(url, 429), reply(url, 503), reply(url, 200, "{\"crates\":[]}")]
  let batch = pubs.resolve_crates(["serde"], pubs.Pacer(0), backoffs)?
  assert batch.error == null and batch.pacer.next_ns == 7000000000
}

test obsolete_http_dates [net, time, error, io] {
  let url = "https://crates.io/api/v1/crates?per_page=50&ids%5B%5D=serde"
  for header in ["Thursday, 01-Jan-70 00:00:03 GMT", "Thu Jan  1 00:00:03 1970", "Thu, 01 Jan 1970 01:00:03 +0100"] {
    let fake = [reply(url, 429, retry_after: header), reply(url, 200, "{\"crates\":[]}")]
    let result = pubs.resolve_crates(["serde"], pubs.Pacer(0), fake)?
    assert result.error == null and result.pacer.next_ns == 4000000000, header
  }
}

test crates_are_batched_and_sorted [net, time, error, io] {
  let names = ["pkg" + (if index < 10 { "0" } else { "" }) + f"{index}" for index in range(51)]
  let first = "https://crates.io/api/v1/crates?per_page=50" + ["&ids%5B%5D=" + name for name in names[..50]].join("")
  let second = "https://crates.io/api/v1/crates?per_page=50&ids%5B%5D=pkg50"
  let fake = [reply(first, 200, "{\"crates\":[]}"), reply(second, 200, "{\"crates\":[]}")]
  let result = pubs.resolve_crates([@names, "pkg01"], pubs.Pacer(0), fake)?
  assert result.error == null and result.rows.len() == 51 and result.rows[0].name == "pkg00" and result.rows[50].name == "pkg50"
  assert result.pacer.next_ns == 2000000000
}

test public_document_failure_categories {
  let url = "https://example.org/pkg"
  assert pubs.published_document(url, reply(url, 404))? == null
  let failed = pubs.published_document(url, reply(url, 503))
  if let Err(problem) = failed {
    assert problem.message == "https://example.org/pkg returned HTTP 503"
  } else {
    fail "accepted 503"
  }

  let malformed = pubs.published_document(url, reply(url, 200, "[]"))
  if let Err(problem) = malformed {
    assert problem.message == "https://example.org/pkg returned malformed data"
  } else {
    fail "accepted array"
  }

  let invalid = pubs.published_document(url, reply(url, 200, "{"))
  if let Err(problem) = invalid {
    assert problem.message == "https://example.org/pkg could not be read"
  } else {
    fail "accepted invalid JSON"
  }
}

test far_future_retry_after_exhausts_budget [net, time, error, io] {
  let url = "https://crates.io/api/v1/crates?per_page=50&ids%5B%5D=serde"
  let result = pubs.resolve_crates(
    ["serde"],
    pubs.Pacer(0),
    [reply(url, 429, retry_after: "Fri, 01 Jan 9999 00:00:00 GMT")],
  )?
  assert result.error == "crates.io kept rate limiting requests after 0s of backoff"
}
