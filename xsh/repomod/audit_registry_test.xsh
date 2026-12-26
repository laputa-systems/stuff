##! Registry results with scripted replies and no network access.
use audit_publications as publications
use audit_registry as registry
use registry.cargo_index as layout

pure reply(url: Str, body: Str, status = 200) -> publications.Reply {
  publications.Reply(url:, status:, body:, retry_after: null)
}

pure pacer() -> publications.Pacer { publications.Pacer(0) }

pure mirrors() -> registry.RegistrySources {
  registry.RegistrySources(
    cargo: "sparse+https://cargo.test/",
    npm: "https://npm.test/",
    python: "https://python.test/",
  )
}

test sparse_index_matches_rust_shard_vectors {
  assert layout.shard_for_name("") == "1"
  assert layout.shard_for_name("a") == "1/a"
  assert layout.shard_for_name("ab") == "2/ab"
  assert layout.shard_for_name("abc") == "3/a/abc"
  assert layout.shard_for_name("abcd") == "ab/cd/abcd"
  assert layout.shard_for_name("serde_json") == "se/rd/serde_json"
  assert layout.shard_for_name("café") == null
  assert layout.shard_for_name("日本語") == null
}

test sparse_audit_validates_before_lowercasing [net, time, error, io] {
  assert registry.cargo_path("Foo_Bar") == "fo/o_/foo_bar"
  assert registry.cargo_path("3D") == "2/3d"
  for name in ["", "K", "ß", "../a", "a/b", "abc\n", "a?b"] {
    assert registry.cargo_path(name) == null
    let outcome = registry.latest("crates", name, mirrors(), pacer(), [])?
    assert outcome.version == null and outcome.error != null
    let lookup = registry.crate_release(name, "1.0", mirrors().cargo, pacer(), [])?
    assert lookup.release == null and lookup.pacer == pacer()
  }
}

test public_registry_latest [net, time, error, io] {
  let fake = [
    reply("https://pypi.org/pypi/Some%20Pkg/json", "{\"info\":{\"version\":\"2.0\"}}"),
    reply("https://registry.npmjs.org/@scope%2Fpkg/latest", "{\"version\":\"3.0\"}"),
    reply("https://proxy.golang.org/github.com/%21foo/%21bar/@latest", "{\"Version\":\"v1.2.3\"}"),
    reply(
      "https://crates.io/api/v1/crates/serde",
      "{\"crate\":{\"max_version\":\"3.0\",\"max_stable_version\":\"2.0\"}}",
    ),
  ]
  assert registry.latest("pypi", "Some Pkg", null, pacer(), fake)?.version == "2.0"
  assert registry.latest("npm", "@scope/pkg", null, pacer(), fake)?.version == "3.0"
  assert registry.latest("go", "github.com/Foo/Bar", null, pacer(), fake)?.version == "v1.2.3"
  assert registry.latest("crates", "serde", null, pacer(), [fake[3]])?.version == "2.0"
  assert registry.latest("unknown", "demo", null, pacer(), fake)?.version == null
}

test mirrors_choose_stable_and_ignore_yanked_or_bad_records [net, time, error, io] {
  let python = "<a href='a'>demo_pkg-2.0rc1.tar.gz</a>\n<a href='b'>demo_pkg-1.9.whl</a>\n<a href='c'>other-9.zip</a>"
  let npm = "{\"versions\":{\"1.0.0\":{},\"1.10.0\":{},\"2.0.0-beta\":{}}}"
  let cargo = "{\"name\":\"foo_bar\",\"vers\":\"2.0\",\"yanked\":true}\n{\"name\":\"foo-bar\",\"vers\":\"1.1\"}\n{\"name\":\"foo_bar\",\"vers\":\"1.2-rc1\"}\n"
  let fake = [
    reply("https://python.test/demo-pkg/", python),
    reply("https://npm.test/@scope%2Fpkg", npm),
    reply("https://cargo.test/fo/o_/foo_bar", cargo),
  ]
  assert registry.latest("pypi", "Demo_Pkg", mirrors(), pacer(), fake)?.version == "1.9"
  assert registry.latest("npm", "@scope/pkg", mirrors(), pacer(), fake)?.version == "1.10.0"
  assert registry.latest("crates", "foo_bar", mirrors(), pacer(), fake)?.version == "1.1"
  assert registry.cargo_path("a") == "1/a" and registry.cargo_path("AB") == "2/ab" and registry.cargo_path("ABC") == "3/a/abc"
  let bad = [reply("https://cargo.test/fo/o_/foo_bar", cargo + "{bad\n")]
  assert registry.latest("crates", "foo_bar", mirrors(), pacer(), bad)?.version == null
}

test history_filters_bad_dates_and_prereleases [net, time, error] {
  let data = "{\"dist-tags\":{\"latest\":\"1.2.0\"},\"time\":{\"created\":\"2020-01-01T00:00:00Z\",\"1.0.0\":\"2020-01-01T00:00:00Z\",\"1.1.0\":\"2020-01-01T01:00:00+01:00\",\"1.2.0-rc1\":\"2021-01-01T00:00:00Z\",\"bad\":\"invalid\"}}"
  let found = registry.release_history("pkg", null, [reply("https://registry.npmjs.org/pkg", data)])?
  assert found != null
  let history = found
  {
    assert history.latest == "1.2.0"
    assert history.published.len() == 2
    assert history.published.get("1.0.0")? == 1577836800.0
    assert history.published.get("1.1.0")? == 1577836800.0
  }
  assert registry.release_history("pkg", null, [reply("https://registry.npmjs.org/pkg", "{}")])? == null
}

test crate_release_mirror_and_public_requirements [net, time, error, io] {
  let mirror = "{\"name\":\"foo_bar\",\"vers\":\"1.0\",\"rust_version\":\"1.70\",\"deps\":[{\"name\":\"renamed\",\"package\":\"real\",\"req\":\"^1\",\"kind\":\"normal\"},{\"name\":\"build\",\"req\":\"^2\",\"kind\":\"build\"},{\"name\":\"skip\",\"req\":\"*\",\"kind\":\"dev\"},{\"name\":\"optional\",\"req\":\"*\",\"kind\":\"normal\",\"optional\":true}]}\n"
  let found = registry.crate_release(
    "foo-bar",
    "1.0",
    "sparse+https://cargo.test",
    pacer(),
    [reply("https://cargo.test/fo/o-/foo-bar", mirror)],
  )?
  assert found.release != null
  let release = found.release
  assert release.rust_version == "1.70" and release.requirements.len() == 2
  assert release.requirements[0][0] == "real" and release.requirements[0][1] == "^1"
  assert release.requirements[1][0] == "build" and release.requirements[1][1] == "^2"
  let url = "https://crates.io/api/v1/crates/serde/1.0"
  let fake = [
    reply(url, "{\"version\":{\"rust_version\":\"1.56\"}}"),
    reply(
      url + "/dependencies",
      "{\"dependencies\":[{\"crate_id\":\"syn\",\"req\":\"^2\",\"kind\":\"build\"},{\"crate_id\":\"opt\",\"req\":\"*\",\"kind\":\"normal\",\"optional\":true}]}",
    ),
  ]
  let public = registry.crate_release("serde", "1.0", null, pacer(), fake)?
  assert public.release != null
  assert public.release.requirements.len() == 1 and public.release.requirements[0][0] == "syn" and public.release.requirements[0][1] == "^2"
  assert public.pacer.next_ns > 0
  let bad = registry.crate_release(
    "foo-bar",
    "1.0",
    "sparse+https://cargo.test",
    pacer(),
    [reply("https://cargo.test/fo/o-/foo-bar", mirror + "{bad\n")],
  )?
  assert bad.release == null
}

test fallbacks_failures_and_rate_limit [net, time, error, io] {
  let url = "https://crates.io/api/v1/crates/a"
  let throttled = publications.Reply(url:, status: 429, body: "", retry_after: "2")
  let success = reply(url, "{\"crate\":{\"max_version\":\"3\"}}")
  let result = registry.latest("crates", "a", null, pacer(), [throttled, success])?
  assert result.version == "3" and result.pacer.next_ns >= 3000000000
  assert registry.latest("npm", "x", null, pacer(), [reply("https://registry.npmjs.org/x/latest", "{bad")])?.version == null
  assert registry.latest("pypi", "x", null, pacer(), [reply("https://pypi.org/pypi/x/json", "{}", 404)])?.version == null
  let history = "{\"versions\":{\"1.0.0\":{},\"2.0.0-beta\":{}},\"time\":{\"1.0.0\":\"2020-01-02\"}}"
  let found = registry.release_history("pkg", null, [reply("https://registry.npmjs.org/pkg", history)])?
  assert found != null and found.latest == "1.0.0" and found.published.len() == 1
}
