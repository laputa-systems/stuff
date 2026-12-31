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
  cache.write(file, {"acme/old": {fetched_at: 1}, "acme/again": {fetched_at: 1}})
  let first = cache.read(file).entries
  let second = cache.read(file).entries
  cache.update(file, second, second.set("acme/two", {fetched_at: 5}).set("acme/again", {fetched_at: 5}))
  cache.update(file, first, first.set("acme/one", {fetched_at: 4}).set("acme/again", {fetched_at: 4}))
  let kept: intent.Object = {
    "acme/old": {fetched_at: 1},
    "acme/again": {fetched_at: 5},
    "acme/two": {fetched_at: 5},
    "acme/one": {fetched_at: 4},
  }
  assert cache.read(file).entries == kept
}

test successful_rollups_require_complete_terminal_contexts {
  let counts = {
    totalCount: 30,
    checkRunCountsByState: [{state: "SUCCESS", count: 8}, {state: "SKIPPED", count: 15}, {state: "IN_PROGRESS", count: 7}],
    statusContextCountsByState: [{state: "SUCCESS", count: 0}],
  }
  let observed = {state: "SUCCESS", contexts: counts}
  assert pulls.observed_ci(observed, false) == .Pending
  let finished = {...counts, checkRunCountsByState: [{state: "SUCCESS", count: 30}]}
  let complete = {...observed, contexts: finished}
  assert pulls.observed_ci(complete, false) == .Green
  assert pulls.observed_ci(complete, true) == .Unknown
  for state in ["FAILURE", "CANCELLED", "TIMED_OUT"] {
    let failed = {...counts, checkRunCountsByState: [{state, count: 30}]}
    assert pulls.observed_ci({...observed, contexts: failed}, false) == .Red
  }
  for state in ["SKIPPED", "FUTURE_STATE"] {
    let unverified = {...counts, checkRunCountsByState: [{state, count: 30}]}
    assert pulls.observed_ci({...observed, contexts: unverified}, false) == .Unknown
  }
  let short = {...finished, totalCount: 31}
  assert pulls.observed_ci({...observed, contexts: short}, false) == .Unknown
  let pending = {...short, statusContextCountsByState: [{state: "PENDING", count: 1}]}
  assert pulls.observed_ci({...observed, contexts: pending}, false) == .Pending
}

test queued_or_unread_heads_do_not_invite_a_merge_or_base_update [fs, net, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "queue")?
  let now = time.now() / 1000
  let stamp = "2026-01-01T00:00:00Z"
  let base = pulls.Pull(
    number: 1, url: "https://github.com/acme/tool/pull/1", title: "edit",
    author: null, draft: false, base: "main", branch: "edit", head_repository: "acme/tool",
    head_sha: sha, ci: .Green, mergeable: .Clean, merge_state: "CLEAN", queued: false,
    created_at: stamp, committed_at: stamp, pushed_at: stamp, push_source: .Pushed, claim: null,
  )
  env ({XDG_CACHE_HOME: f"{root}/cache", GITHUB_API_URL: ""}) {
    let membership: List[Bool?] = [false, true, null]
    for queued in membership {
      let rows: List[pulls.Pull] = [
        {...base, queued},
        {...base, number: 2, queued, mergeable: .Conflicting},
        {...base, number: 3, queued, ci: .Absent},
        {...base, number: 4, queued, ci: .Red},
        {...base, number: 5, queued, merge_state: "BEHIND"},
      ]
      cache.write(cache.forge_file(github.public_api, "fleet-prs-v1.json"),
        {"acme/tool": {fetched_at: now, pulls: rows, note: null}})
      let report = pulls.report(["acme/tool"], "offline", 24)?
      assert report.rows.len() == 5
      for name in ["ready_to_merge", "needs_base_merge", "unchecked", "needs_fix"] {
        assert (report.counts.get(name) ?? 0) == (if queued == false { 1 } else { 0 })
      }
      assert (report.counts.get("queued") ?? 0) == (if queued == true { 5 } else { 0 })
      assert (report.counts.get("queue_unknown") ?? 0) == (if queued == null { 5 } else { 0 })
    }
  }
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
