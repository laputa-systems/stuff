##! Which cache file each GitHub API origin uses.

use cache
use facts
use github
use intent
use pulls
use views

const sha = "0123456789abcdef0123456789abcdef01234567"
const other = "https://forge.example/api/v3"

test github_com_keeps_its_paths_and_every_other_origin_gets_its_own [env, error] {
  env ({XDG_CACHE_HOME: "/cache"}) {
    var seen: Set[Str] = set.empty()
    for base in [
      github.public_api,
      other,
      "https://forge.example:8443/api/v3",
      "http://127.0.0.1:1",
      "http://127.0.0.1:2",
    ] {
      let location = f"{cache.forge_file(base, "ci.json")}"
      assert location.starts_with("/cache/repomod/") and location.ends_with("/ci.json")
      assert ! (location in seen)
      seen = seen.add(location)
    }

    assert f"{cache.forge_file(github.public_api, "ci.json")}" == "/cache/repomod/ci.json"
  }?
}

test a_cache_keeps_what_other_processes_saved_meanwhile [fs, error] { |ctx|
  let file = test.temp_dir(ctx, name: "shared-cache")? / "ci.json"
  cache.write(file, {"acme/old": {fetched_at: 1}, "acme/again": {fetched_at: 1}})?
  let first = cache.read(file).entries
  let second = cache.read(file).entries
  cache.update(file, second, second.set("acme/two", {fetched_at: 5}).set("acme/again", {fetched_at: 5}))?
  cache.update(file, first, first.set("acme/one", {fetched_at: 4}).set("acme/again", {fetched_at: 4}))?
  let kept: intent.Object = {
    "acme/old": {fetched_at: 1},
    "acme/again": {fetched_at: 5},
    "acme/two": {fetched_at: 5},
    "acme/one": {fetched_at: 4},
  }
  assert cache.read(file).entries == kept
}

test offline_metadata_and_pulls_come_only_from_the_selected_forge [fs, net, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "forges")?
  let data: intent.Object = {
    version: 4,
    workspace: {root: f"{root}/repos", personal_owner: "acme"},
    repos: {acme: {tool: ["tool"]}},
  }
  let remote: intent.Object = {
    repository: "acme/tool",
    default_branch: "main",
    sha,
    archived: false,
    error: null,
    parent: null,
    parent_branch: null,
    parent_sha: null,
    private: false,
    committed_at: "2026-01-01T00:00:00Z",
  }
  let raw: intent.Object = {
    views: ["repositories"],
    freshness: "offline",
    select: {owners: [], tags: [], repos: ["acme/tool"]},
  }
  let request = views.normalize_snapshot(raw, views.inventory(data)?)?
  let paths = {XDG_CACHE_HOME: f"{root}/cache", REPOMOD_ROOT: f"{root}/repos"}
  let now = time.now() / 1000
  env (paths) {
    cache.write(cache.forge_file(github.public_api, "fleet-metadata-v1.json"), {"acme/tool": {fetched_at: now, remote}})
    cache.write(
      cache.forge_file(github.public_api, "fleet-prs-v1.json"),
      {"acme/tool": {fetched_at: now, pulls: [], note: null}},
    )
  }
  for case in [{base: "", seen: true}, {base: other, seen: false}] {
    let overlay = {...paths, GITHUB_API_URL: case.base}
    let observed = env (overlay) { facts.collect(data, request, root, time.now() * 1000000)? }?
    let row = intent.object_at(intent.object_at(observed, "metadata")?, "acme/tool") ?? {}
    let read = intent.field(row, "sha") == sha
    assert read == case.seen
    let listed = env (overlay) { pulls.report(["acme/tool"], "offline", 24)? }?
    assert listed.errors.is_empty() == case.seen
  }
}
