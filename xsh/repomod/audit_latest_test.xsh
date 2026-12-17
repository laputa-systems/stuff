##! Offline latest resolution and release-age policy.
use audit_catalog as catalog
use audit_latest as latest
use audit_publications as publications
use audit_registry as registry
use fleet.intent

pure row(name: Str, policy: latest.ReleasePolicy? = null) -> latest.LockedDependency {
  latest.LockedDependency(ecosystem: "npm", name:, locked: "1.0.0", direct: true, release_policy: policy)
}

pure value(result: latest.Resolution, name: Str) -> Str? {
  for entry in result.results { return entry.version when entry.name == name }
  null
}

test age_and_exemptions {
  let policy = latest.ReleasePolicy(60, ["@scope/*@2.0.0 || 2.1.0", "safe-?"])
  assert latest.exempts(policy, "@scope/pkg", "2.1.0")
  assert ! latest.exempts(policy, "@scope/pkg", "3.0.0")
  assert latest.exempts(policy, "safe-a", "3.0.0")
  assert ! latest.exempts(policy, "safe-ab", "3.0.0")
  let releases = registry.ReleaseHistory("2.0.0", {"1.0.0": 100.0, "1.9.0": 4900.0, "2.0.0": 4900.0, "3.0.0": 1.0})
  assert latest.newest_installable("other", releases, policy, 5000.0) == "1.0.0"
  assert latest.newest_installable("@scope/pkg", releases, policy, 5000.0) == "2.0.0"
  assert latest.newest_installable("other", releases, policy, 100.0) == null
}

test cached_offline_and_override [net, time, error, io] {
  let cached: intent.Object = {version: "2.0.0", fetched_at: 0.0}
  let entries: intent.Object = {"npm:demo:1.0.0": cached}
  let document: intent.Object = {latest: entries}
  let pacer = publications.Pacer(0)
  let offline = latest.resolve_latest(
    [row("demo"), row("missing")],
    true,
    true,
    document,
    1000000.0,
    null,
    pacer,
    [],
    null,
  )?
  assert value(offline, "demo") == "2.0.0"
  assert value(offline, "missing") == null
  let override = latest.Override(ecosystem: "npm", name: "demo", version: "4.0.0")
  let forced = latest.resolve_latest([row("demo")], true, false, document, 1000000.0, null, pacer, [], [override])?
  assert value(forced, "demo") == "4.0.0"
  assert latest.latest_cache_key("npm", "public", "Demo", "1") == "npm:demo:1"
  assert latest.latest_cache_key("npm", "https://mirror", "Demo", "1") == "npm:https://mirror:demo:1"
}

test cached_aged_releases_are_partitioned [net, time, error, io] {
  let published: intent.Object = {"1.0.0": 1.0, "2.0.0": 10000.0}
  let releases: intent.Object = {latest: "2.0.0", published}
  let entry: intent.Object = {releases, fetched_at: 1.0}
  let entries: intent.Object = {"https://mirror:demo": entry}
  let document: intent.Object = {npm_releases: entries}
  let policy = latest.ReleasePolicy(60, [])
  let sources = registry.RegistrySources(cargo: null, npm: "https://mirror", python: null)
  let result = latest.resolve_latest(
    [row("demo", policy)],
    true,
    true,
    document,
    10001.0,
    sources,
    publications.Pacer(0),
    [],
    null,
  )?
  assert value(result, "demo") == "1.0.0"
  let missing = latest.resolve_latest(
    [row("demo", policy)],
    true,
    false,
    document,
    10001.0,
    null,
    publications.Pacer(0),
    [],
    null,
  )?
  assert value(missing, "demo") == null
}

test fetched_results_and_cached_release_history [net, time, error, io] {
  let pacer = publications.Pacer(0)
  let fixture = publications.Reply(
    url: "https://registry.npmjs.org/demo/latest",
    status: 200,
    body: "{\"version\":\"2.0.0\"}",
    retry_after: null,
  )
  let initial: intent.Object = {}
  let fetched = latest.resolve_latest([row("demo")], false, false, initial, 10000.0, null, pacer, [fixture], null)?
  assert value(fetched, "demo") == "2.0.0"
  let reused = latest.resolve_latest([row("demo")], false, false, fetched.cache, 10001.0, null, pacer, [], null)?
  assert value(reused, "demo") == "2.0.0"
  let refreshed = latest.resolve_latest([row("demo")], false, true, fetched.cache, 10001.0, null, pacer, [], null)?
  assert value(refreshed, "demo") == null
  let times = publications.Reply(
    url: "https://registry.npmjs.org/demo",
    status: 200,
    body: "{\"dist-tags\":{\"latest\":\"2.0.0\"},\"time\":{\"1.0.0\":\"1970-01-01T00:00:01Z\",\"2.0.0\":\"1970-01-01T02:46:40Z\"}}",
    retry_after: null,
  )
  let policy = latest.ReleasePolicy(60, [])
  let aged = latest.resolve_latest([row("demo", policy)], false, false, initial, 10001.0, null, pacer, [times], null)?
  assert value(aged, "demo") == "1.0.0"
  let again = latest.resolve_latest([row("demo", policy)], false, false, aged.cache, 10002.0, null, pacer, [], null)?
  assert value(again, "demo") == "1.0.0"
}

test fetched_size_requires_a_result [error] {
  let size = catalog.PackageSize(bytes: 5, kind: "wheel", files: null, platform: null, os: null, cpu: null, libc: null)
  let sizes = latest.fetched("pypi", "demo", "1.0", size)?
  assert sizes.get("1.0")?.bytes == 5
  assert latest.fetched("pypi", "demo", "1.0", null) is Err(_)
}

test malformed_cached_history_fails_when_used [net, time, error, io] {
  let bad: intent.Object = {latest: "2.0"}
  let entry: intent.Object = {releases: bad, fetched_at: 0.0}
  let entries: intent.Object = {"public:demo": entry}
  let doc: intent.Object = {npm_releases: entries}
  let policy = latest.ReleasePolicy(1, [])
  let result = latest.resolve_latest(
    [row("demo", policy)],
    true,
    false,
    doc,
    100.0,
    null,
    publications.Pacer(0),
    [],
    null,
  )
  assert result is Err(_)
}

test missing_duplicate_lock_versions_update_both_cache_entries [net, time, error, io] {
  let first = row("demo")
  let second = latest.LockedDependency(
    ecosystem: "npm",
    name: "demo",
    locked: "1.1.0",
    direct: false,
    release_policy: null,
  )
  let fixture = publications.Reply(
    url: "https://registry.npmjs.org/demo/latest",
    status: 200,
    body: "{\"version\":\"2.0.0\"}",
    retry_after: null,
  )
  let empty: intent.Object = {}
  let result = latest.resolve_latest(
    [first, second],
    false,
    false,
    empty,
    100.0,
    null,
    publications.Pacer(0),
    [fixture],
    null,
  )?
  let entries = intent.field(result.cache, "latest").require(intent.Object)?
  assert "npm:demo:1.0.0" in entries
  assert "npm:demo:1.1.0" in entries
  assert result.results.len() == 1
}

test independent_fetched_packages [net, time, error, io] {
  let one = row("alpha")
  let two = latest.LockedDependency(ecosystem: "pypi", name: "beta", locked: "1", direct: true, release_policy: null)
  let replies = [
    publications.Reply(
      url: "https://registry.npmjs.org/alpha/latest",
      status: 200,
      body: "{\"version\":\"2.0\"}",
      retry_after: null,
    ),
    publications.Reply(
      url: "https://pypi.org/pypi/beta/json",
      status: 200,
      body: "{\"info\":{\"version\":\"3.0\"}}",
      retry_after: null,
    ),
  ]
  let empty: intent.Object = {}
  let result = latest.resolve_latest([one, two], false, false, empty, 100.0, null, publications.Pacer(0), replies, null)?
  assert value(result, "alpha") == "2.0"
  assert value(result, "beta") == "3.0"
}

test crates_keep_shared_pacing [net, time, error, io] {
  let crate = latest.LockedDependency(
    ecosystem: "crates",
    name: "serde",
    locked: "1",
    direct: true,
    release_policy: null,
  )
  let fixture = publications.Reply(
    url: "https://crates.io/api/v1/crates/serde",
    status: 200,
    body: "{\"crate\":{\"max_stable_version\":\"2.0\"}}",
    retry_after: null,
  )
  let empty: intent.Object = {}
  let result = latest.resolve_latest(
    [crate],
    false,
    false,
    empty,
    100.0,
    null,
    publications.Pacer(1000000000),
    [fixture],
    null,
  )?
  assert value(result, "serde") == "2.0"
  assert result.pacer.next_ns == 2000000000
}
