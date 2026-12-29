##! Offline status observations, selection, cache and error behavior.
use fleet.cache
use fleet.claims
use fleet.facts
use fleet.github
use fleet.intent
use fleet.remote_status
use fleet.views
use selection
use status

const sha_a = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const sha_b = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const forge = "https://api.example.invalid"

type World = {root: Path, cache: Path, workspace: Path, catalog: Path, data: intent.Object}

proc write_cache(directory: Path, name: Str, entries: intent.Object) {
  (directory / name).write_atomic(codec.encode("json", {version: 1, entries})? + "\n")
  Ok(())
}

proc cached_file(storage: Path, name: Str) -> Result[Path, Error] {
  env ({XDG_CACHE_HOME: f"{storage}"}) { cache.forge_file(forge, name) }
}

proc world(root: Path) -> Result[World, Error] {
  let workspace = root / "workspace"
  let storage = root / "cache"
  let dir = cached_file(storage, "ci.json")?.parent()
  dir.mkdir()
  workspace.mkdir()
  let data: intent.Object = {
    version: 4,
    workspace: {root: f"{workspace}", personal_owner: "acme"},
    repos: {acme: {app: ["app"], lib: ["library"], secret: ["tool"], upstreamed: ["tool", "fork"]}},
  }
  let catalog = root / "catalog.toml"
  catalog.write(
    f"version = 4\n[workspace]\nroot = '{workspace}'\npersonal_owner = 'acme'\n[repos.acme]\napp = ['app']\nlib = ['library']\nsecret = ['tool']\nupstreamed = ['tool', 'fork']\n",
  )
  let visibility: intent.Object = {
    "acme/app": {private: false, fetched_at: 1},
    "acme/lib": {private: false, fetched_at: 1},
    "acme/secret": {private: true, fetched_at: 1},
    "acme/upstreamed": {private: false, fetched_at: 1},
  }
  write_cache(dir, "visibility.json", visibility)
  let ci: intent.Object = {
    "acme/app@old": {
      default_branch: "main",
      sha: sha_a,
      state: "failed",
      checks: [],
      fetched_at: 2,
    },
    "acme/app@new": {
      default_branch: "main",
      sha: sha_b,
      state: "passed",
      checks: [
        {
          name: "build",
          state: "success",
          url: "https://example.invalid/check",
          source: "GitHub Actions",
        },
      ],
      workflow_source: "actions-runs-v4",
      workflows: [
        {
          name: "ci",
          state: "passed",
          url: null,
          path: ".github/workflows/ci.yml",
        },
      ],
      fetched_at: 3,
    },
    "acme/lib@head": {
      default_branch: "main",
      sha: sha_a,
      state: "failed",
      checks: [
        {
          name: "test",
          state: "failure",
          url: "https://example.invalid/failure",
          source: "GitHub Actions",
        },
      ],
      workflow_source: "actions-runs-v4",
      workflows: [
        {
          name: "test",
          state: "failed",
          url: null,
          path: ".github/workflows/test.yml",
        },
        {
          name: "Lint",
          state: "passed",
          url: null,
          path: ".github/workflows/lint.yml",
        },
      ],
      fetched_at: 3,
    },
    "acme/secret@head": {
      default_branch: "main",
      sha: sha_a,
      state: "failed",
      checks: [],
      fetched_at: 3,
    },
    "acme/upstreamed@head": {
      default_branch: "main",
      sha: sha_a,
      state: "passed",
      checks: [],
      fork_check_source: "fork-workflows-v2",
      workflow_source: "actions-runs-v4",
      workflows: [
        {
          name: "ci",
          state: "passed",
          url: null,
          path: ".github/workflows/ci.yml",
        },
        {
          name: "nightly",
          state: "failed",
          url: null,
          path: ".github/workflows/nightly.yml",
        },
      ],
      fetched_at: 3,
    },
  }
  write_cache(dir, "ci.json", ci)
  let releases: intent.Object = {
    "acme/app@head": {tag: "v1.0.0", state: "up-to-date", commits_since: 0, fetched_at: 3},
    "acme/lib@head": {tag: "v2.0.0/rc 1", state: "behind", commits_since: 12, prerelease: true, fetched_at: 3},
  }
  write_cache(dir, "releases-v2.json", releases)
  let upstream: intent.Object = {
    "acme/upstreamed@head": {
      parent: "up/stream",
      parent_branch: "release/1.x",
      behind_by: 3,
      ahead_by: 1,
      state: "diverged",
      fetched_at: 3,
    },
  }
  write_cache(dir, "upstream.json", upstream)
  Ok({root, cache: storage, workspace, catalog, data})
}

pure options(
  repos: List[Str] = [],
  tags: List[Str] = [],
  include_private = false,
  refresh = false,
  checkout: Path? = null,
) -> status.Options {
  let filters = selection.Filters(repos:, owners: [], tags:, rules: [], include_private:)
  status.Options(filters:, offline: true, refresh:, checkout_override: checkout)
}

proc observe(w: World, opts: status.Options) -> Result[status.Report, Error] {
  env ({
    XDG_CACHE_HOME: f"{w.cache}",
    REPOMOD_ROOT: f"{w.workspace}",
    GITHUB_API_URL: forge,
    GH_ENTERPRISE_TOKEN: "must-not-be-sent",
    GIT_CONFIG_GLOBAL: "/dev/null",
    GIT_CONFIG_NOSYSTEM: "1",
    GIT_TERMINAL_PROMPT: "0",
  }) {
    status.collect(w.data, opts)?
  }?
}

pure row(rows: List[intent.Object], name: Str) -> Result[intent.Object, Error] {
  for item in rows { return Ok(item) when intent.field(item, "repository") == name }
  fail f"missing status row: {name}"
}

pure names(rows: List[intent.Object]) -> Result[List[Str], Error] {
  Ok([intent.field(item, "repository").require(Str)? for item in rows])
}

test offline_cache_visibility_and_fork_filtering [fs, net, process, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  let cache_file = cached_file(w.cache, "ci.json")?
  let before = cache_file.read_text()?
  let report = observe(w, options())?
  assert names(report.rows)? == ["acme/app", "acme/lib", "acme/upstreamed"]
  let app = row(report.rows, "acme/app")?
  assert intent.field(app, "ci_state") is "passed"
  assert intent.field(app, "ci_sha") == sha_b
  assert intent.field(app, "ci_cached") is true
  assert intent.field(app, "default_branch") is "main"
  assert intent.field(app, "open_prs") == null
  assert intent.field(intent.object_at(app, "release")?, "state") is "up-to-date"
  let lib = row(report.rows, "acme/lib")?
  let release = intent.object_at(lib, "release")?
  assert intent.field(lib, "ci_state") is "failed"
  assert intent.field(release, "tag") is "v2.0.0/rc 1"
  assert intent.field(release, "commits_since") is 12
  assert intent.field(release, "prerelease") is true
  let fork = row(report.rows, "acme/upstreamed")?
  let workflows = intent.field(fork, "workflows").require(List[intent.Object])?
  assert [intent.field(item, "name").require(Str)? for item in workflows] == ["ci"]
  assert intent.field(intent.object_at(fork, "upstream")?, "behind_by") is 3
  assert cache_file.read_text()? == before
}

test another_forge_reads_none_of_these_observations [fs, net, process, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  let selected = ["acme/lib", "acme/upstreamed"]
  for case in [
    {base: forge, seen: true},
    {base: forge + "/", seen: true},
    {base: "https://other.example.invalid", seen: false},
    {base: "", seen: false},
  ] {
    let overlay = {XDG_CACHE_HOME: f"{w.cache}", REPOMOD_ROOT: f"{w.workspace}", GITHUB_API_URL: case.base}
    let found = env (overlay) { remote_status.offline(selected, set.empty(), false, 10000000000)? }?
    let failed = found.ci.get("acme/lib")?.state == "failed"
    let released = intent.field(found.releases.get("acme/lib")?, "tag") is "v2.0.0/rc 1"
    let compared = "acme/upstreamed" in found.upstream
    assert [failed, released, compared] == [case.seen, case.seen, case.seen]
    let report = env (overlay) { status.collect(w.data, options(repos: ["lib"])) }?
    if let Err(problem) = report {
      assert ! case.seen
      assert problem.message == "visibility is not cached for acme/lib; run once without --offline"
    } else {
      assert case.seen
    }
  }
}

test private_explicit_selection_tag_filters_and_refresh [fs, net, process, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  assert names(observe(w, options(include_private: true))?.rows)? == [
    "acme/app",
    "acme/lib",
    "acme/secret",
    "acme/upstreamed",
  ]
  assert names(observe(w, options(repos: ["secret"]))?.rows)? == ["acme/secret"]
  assert names(observe(w, options(tags: ["library", "app"]))?.rows)? == ["acme/app", "acme/lib"]
  assert names(observe(w, options(repos: ["lib", "app"]))?.rows)? == ["acme/lib", "acme/app"]
  let refreshed = observe(w, options(repos: ["app"], refresh: true))?
  let app = row(refreshed.rows, "acme/app")?
  assert intent.field(app, "ci_state") is "unknown"
  assert intent.field(app, "ci_cached") is false
  assert intent.field(intent.object_at(app, "release")?, "state") is "up-to-date"
}

type Run = {stdout: Str, stderr: Str, code: Int}

type Header = {name: Str, value: Str}

type Http = {
  body: Bytes,
  bytes: Int,
  effective_url: Str,
  headers: List[Header],
  reason: Str,
  redirect_count: Int,
  status: Int,
  truncated: Bool,
  url: Str,
}

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

proc command(w: World, ctx: Ctx, arguments: List[Str]) -> Result[Run, Error] {
  let runner = ctx.xsh_bin
  let cli = ctx.core_dir / "repomod/cli.xsh"
  let catalog = w.catalog
  env ({
    XDG_CACHE_HOME: f"{w.cache}",
    REPOMOD_ROOT: f"{w.workspace}",
    GITHUB_API_URL: forge,
    GH_ENTERPRISE_TOKEN: "must-not-be-sent",
    GIT_CONFIG_GLOBAL: "/dev/null",
    GIT_CONFIG_NOSYSTEM: "1",
    GIT_TERMINAL_PROMPT: "0",
  }) {
    let result = run.capture --text --timeout=30s $runner $cli status --catalog $catalog @arguments
    {stdout: result.stdout, stderr: result.stderr, code: result.status.shell_code()?}
  }?
}

proc git(directory: Path, arguments: List[Str]) {
  let result = run.capture --text --timeout=10s GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    GIT_TERMINAL_PROMPT=0 git -C $directory -c core.hooksPath=/dev/null -c user.name=fixture -c \
    "user.email=fixture@example.invalid" @arguments
  fail f"git fixture failed: {result.stderr}" unless result.status.ok
  Ok(())
}

proc dirty_checkout(w: World) {
  let checkout = w.workspace / "lib"
  checkout.mkdir()
  git(checkout, ["init", "--initial-branch=main", "-q"])
  git(checkout, ["remote", "add", "origin", "https://github.com/acme/lib.git"])
  git(checkout, ["commit", "--allow-empty", "-qm", "baseline"])
  git(checkout, ["checkout", "-qb", "topic"])
  (checkout / "TODO.md").write("### LIB-1 · P2 · keep parity\n")
  Ok(())
}

pure json_rows(output: Run) -> Result[List[intent.Object], Error] {
  fail f"status command failed ({output.code}): {output.stderr}" when output.code != 0
  codec.decode("json", output.stdout)?.require()
}

test a_slow_checkout_is_not_observed_and_spares_the_rest [fs, process, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  dirty_checkout(w)
  let stalled = ctx.temp_root / "stalled"
  stalled.mkdir()
  (stalled / "git").write("#!/bin/sh\nexec sleep 30\n")
  (stalled / "git").chmod(0o755)
  let search = e"PATH"?
  let known = views.inventory(w.data)?
  let targets = ["acme/app", "acme/lib"]
  let report = env ({
    XDG_CACHE_HOME: f"{w.cache}",
    REPOMOD_ROOT: f"{w.workspace}",
    GITHUB_API_URL: forge,
    PATH: f"{stalled}:{search}",
  }) {
    facts.status_report(w.data, known, targets, {}, time.now() * 1000000, true, null, limit: 100ms)
  }?
  assert names(report.rows)? == targets
  assert intent.field(row(report.rows, "acme/app")?, "local") is "missing"
  let slow = row(report.rows, "acme/lib")?
  assert intent.field(slow, "local") is "not observed"
  assert intent.field(slow, "dirty") == null
  assert intent.field(slow, "ci_state") is "failed"
  let shown = [item for item in status.dashboard_items(slow) if item.area == "local"]
  assert shown.len() == 1 and shown[0].label == "not observed" and shown[0].level == "33"
  assert "Git took too long" in codec.encode("json", intent.object_at(report.coverage, "checkout")?)?
}

test a_broken_checkout_is_not_observed_and_spares_the_rest [fs, process, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  dirty_checkout(w)
  let broken = w.workspace / "app"
  broken.mkdir()
  git(broken, ["init", "--initial-branch=main", "-q"])
  git(broken, ["remote", "add", "origin", "https://github.com/acme/app.git"])
  git(broken, ["commit", "--allow-empty", "-qm", "baseline"])
  (broken / ".git/index").write("not an index")
  let known = views.inventory(w.data)?
  let targets = ["acme/app", "acme/lib"]
  let report = env ({XDG_CACHE_HOME: f"{w.cache}", REPOMOD_ROOT: f"{w.workspace}", GITHUB_API_URL: forge}) {
    facts.status_report(w.data, known, targets, {}, time.now() * 1000000, true, null)
  }?
  assert names(report.rows)? == targets
  let app = row(report.rows, "acme/app")?
  assert intent.field(app, "local") is "not observed", codec.encode("json", app)?
  assert intent.field(app, "dirty") == null
  assert intent.field(row(report.rows, "acme/lib")?, "dirty") is true
}

test cli_offline_dirty_failed_and_selection_filters [fs, net, process, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  dirty_checkout(w)
  let all = json_rows(command(w, ctx, ["--offline", "--json"])?)?
  assert names(all)? == ["acme/app", "acme/lib", "acme/upstreamed"]
  let dirty = json_rows(command(w, ctx, ["--offline", "--dirty", "--json"])?)?
  assert names(dirty)? == ["acme/lib"]
  let lib = dirty[0]
  assert intent.field(lib, "dirty") is true
  assert intent.field(lib, "branch") is "topic"
  assert intent.field(lib, "todo_items") is 1
  let tickets = w.workspace / "lib/work/tickets"
  tickets.mkdir()
  for {name, id, state} in [
    {name: "staged", id: "LIB-1", state: "open"},
    {name: "typed", id: "LIB-2", state: "open"},
    {name: "done", id: "LIB-3", state: "closed"},
  ] {
    (tickets / f"{name}.json").write(json.encode({kind: "ticket", ref: {repo: "acme/lib", id}, state})?)
  }
  (tickets / "gate.json").write(json.encode({kind: "gate", id: "check"})?)
  let typed = json_rows(command(w, ctx, ["--offline", "--dirty", "--json"])?)?
  assert intent.field(typed[0], "todo_items") is 2
  (tickets / "broken.json").write("{")
  let unknown = json_rows(command(w, ctx, ["--offline", "--dirty", "--json"])?)?
  assert intent.field(unknown[0], "todo_items") is null
  let work = w.workspace / "lib/work"
  (tickets / "broken.json").remove()
  (tickets / "linked.json").symlink(to: p"typed.json")
  let linked_record = json_rows(command(w, ctx, ["--offline", "--dirty", "--json"])?)?
  assert intent.field(linked_record[0], "todo_items") is null
  (tickets / "linked.json").remove()
  let outside = test.temp_dir(ctx, name: "outside-work")?
  work.rename(to: outside / "work")
  work.symlink(to: outside / "work")
  let linked = json_rows(command(w, ctx, ["--offline", "--dirty", "--json"])?)?
  assert intent.field(linked[0], "todo_items") is null
  let failed = json_rows(command(w, ctx, ["--offline", "--failed", "--json"])?)?
  assert names(failed)? == ["acme/lib", "acme/upstreamed"]
  let both = json_rows(command(w, ctx, ["--offline", "--dirty", "--failed", "--json"])?)?
  assert names(both)? == ["acme/lib"]
  let tags = json_rows(command(w, ctx, ["--offline", "--tag", "library", "--tag", "app", "--json"])?)?
  assert names(tags)? == ["acme/app", "acme/lib"]
  let private = json_rows(command(w, ctx, ["--offline", "--repo", "secret", "--json"])?)?
  assert names(private)? == ["acme/secret"]
}

test cli_refuses_missing_visibility_and_invalid_selection [fs, net, process, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  let file = cached_file(w.cache, "visibility.json")?
  file.remove()
  let missing = command(w, ctx, ["--offline", "--repo", "app", "--json"])?
  assert missing.code == 2
  assert missing.stdout == ""
  assert missing.stderr == "repomod: visibility is not cached for acme/app; run once without --offline\n"
  file.write("{\"version\":2,\"entries\":{}}\n")
  let malformed = command(w, ctx, ["--offline", "--repo", "app", "--json"])?
  assert malformed.code == 2 and malformed.stdout == ""
  assert "CI cache has an unsupported format" in malformed.stderr
  for args in [
    ["--repo", "nothing"],
    ["--tag", "nonsense"],
    ["--tag", "tool", "--tag", "tool"],
    ["--repo", "a/b/c"],
    ["--repo", ".."],
  ] {
    let result = command(w, ctx, ["--offline", @args])?
    assert result.code == 2
    assert result.stdout == ""
  }
}

test failure_filter_and_attention_rendering [error] {
  let normal: intent.Object = {
    local: "clean",
    dirty: false,
    ci_state: "passed",
    ci_exempt: false,
    workflows: [{name: "ci", state: "passed"}],
    open_prs: [],
    upstream: null,
    release: {state: "up-to-date", commits_since: 0},
  }
  assert ! status.matches(normal, false, true)
  assert ! status.matches(normal, true, false)
  let workflows = normal.set("ci_state", "failed")
    .set(
      "workflows",
      [{name: "test", state: "failed", url: "https://example.invalid/failure"}, {name: "Lint", state: "passed"}],
    )
    .set("release", {tag: "v1.0.0", state: "behind", commits_since: 10})
  assert status.matches(workflows, false, true)
  let items = status.dashboard_items(workflows)
  assert [item.label for item in items] == ["FAIL test", "v1.0.0 · 10 since"]
  assert [item.label for item in items if item.area == "workflows"] == ["FAIL test"]
  let exempt = workflows.set("ci_exempt", true)
  assert ! status.matches(exempt, false, true)
  let conflict = exempt.set("open_prs", [{number: 7, mergeable: "CONFLICTING", merge_state: "DIRTY"}])
  assert status.matches(conflict, false, true)
  let behind = exempt.set("upstream", {parent: "up/stream", behind_by: 3, ahead_by: 1, state: "diverged"})
  assert status.matches(behind, false, true)
  assert ! status.matches(behind, true, true)
}

test stale_and_invalid_cache_observations [error] {
  let entries: intent.Object = {
    "acme/lib@old": {default_branch: "main", sha: sha_a, state: "passed", checks: [], fetched_at: 2},
    "acme/lib@new": {default_branch: "main", sha: sha_b, state: "failed", checks: [], fetched_at: 3},
  }
  let cached = cache.Cached(entries:, problem: null)
  let old = remote_status.stale_ci(cached, "acme/lib", false, "rollup unavailable", 10000000000)
  assert old.state == "stale"
  assert old.sha == sha_b
  assert old.cached
  assert old.age == 7
  assert old.error == "rollup unavailable"
  let fork = remote_status.offline_ci(cached, "acme/lib", true, false, 10000000000)
  assert fork.state == "unknown" and ! fork.cached
  assert fork.error == "no cached CI result"
  let refresh = remote_status.offline_ci(cached, "acme/lib", false, true, 10000000000)
  assert refresh.state == "unknown" and ! refresh.cached
  let invalid: intent.Object = {"acme/lib@head": {tag: "bad", state: "bogus", commits_since: 12, fetched_at: 3}}
  let release = remote_status.offline_release(cache.Cached(invalid, null), "acme/lib", 10000000000)
  assert intent.field(release, "state") is "unknown"
  assert intent.field(release, "error") is "no cached release result"
  let release_entries: intent.Object = {"acme/lib@head": {tag: "v1", state: "behind", commits_since: 12, fetched_at: 3}}
  let stale = remote_status.stale_release(cache.Cached(release_entries, null), "acme/lib", sha_b, "boom", 10000000000)
  assert intent.field(stale, "cached") is true
  assert intent.field(stale, "tag") is "v1"
  assert intent.field(stale, "error") is "boom"
}

test token_is_rejected_before_an_insecure_api_request [fs, net, process, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  let replies: List[Result[Http, Error]] = []
  let fake: Result[List[Result[Http, Error]], Error] = Ok(replies)
  test.mock(ctx, "net.request_many", {concurrency: 8}, fake)
  let opts = options(repos: ["app"])
  let live: status.Options = {...opts, offline: false}
  let result = env ({
    XDG_CACHE_HOME: f"{w.cache}",
    REPOMOD_ROOT: f"{w.workspace}",
    GITHUB_API_URL: "http://github.invalid",
    GH_ENTERPRISE_TOKEN: "secret",
  }) { status.collect(w.data, live) }?
  if let Err(problem) = result {
    assert problem.message == "cannot read the visibility of acme/app: refusing to send a GitHub token to http://github.invalid; the API URL must use https"
    assert ! ("secret" in problem.message)
  } else {
    fail "insecure API origin must be refused"
  }
}

test cli_explicit_checkout_requires_one_matching_real_checkout [fs, net, process, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  dirty_checkout(w)
  let checkout = w.workspace / "lib"
  let valid = json_rows(command(w, ctx, ["--offline", "--repo", "lib", "--checkout", f"{checkout}", "--json"])?)?
  assert names(valid)? == ["acme/lib"]
  assert intent.field(valid[0], "dirty") is true
  let link = w.root / "link"
  link.symlink(to: checkout)
  for args in [
    ["--checkout", f"{checkout}"],
    ["--repo", "app", "--repo", "lib", "--checkout", f"{checkout}"],
    ["--repo", "lib", "--checkout", f"{link}"],
    ["--repo", "app", "--checkout", f"{checkout}"],
    ["--repo", "app", "--checkout", f"{w.root / "absent"}"],
  ] {
    let result = command(w, ctx, ["--offline", @args])?
    assert result.code == 2 and result.stdout == ""
  }
}

proc mock_batch(ctx: Ctx, status_code: Int, body: Str, retry_after = false, concurrency = 16) {
  let headers: List[Header] = if retry_after { [{name: "Retry-After", value: "0"}] } else { [] }
  let raw = bytes.from_text(body)
  let response: Http = Http(
    body: raw,
    bytes: raw.len(),
    effective_url: "https://example.invalid",
    headers:,
    reason: "fixture",
    redirect_count: 0,
    status: status_code,
    truncated: false,
    url: "https://example.invalid",
  )
  let replies: List[Result[Http, Error]] = [Ok(response)]
  let result: Result[List[Result[Http, Error]], Error] = Ok(replies)
  test.mock(ctx, "net.request_many", {concurrency}, result)
  Ok(())
}

test live_ci_failure_uses_stale_cache [fs, net, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  let ci_file = cached_file(w.cache, "ci.json")?
  let before = ci_file.read_text()?
  mock_batch(
    ctx,
    200,
    "{\"data\":{\"r0\":{\"object\":{\"statusCheckRollup\":null}}},\"errors\":[{\"message\":\"query resource limit exceeded\",\"path\":[\"r0\",\"object\"]}]}",
  )
  mock_batch(ctx, 403, "{\"message\":\"boom\"}")
  let connection = github_client()
  let remotes: intent.Object = {"acme/lib": {default_branch: "main", sha: sha_b, error: null}}
  let observed = env ({XDG_CACHE_HOME: f"{w.cache}"}) {
    remote_status.live_ci(connection, ["acme/lib"], set.empty(), remotes, true, 10000000000)?
  }?
  let ci = observed.get("acme/lib")?
  assert ci.state == "stale" and ci.cached
  assert ci.sha == sha_a
  assert ci.error == "query resource limit exceeded; GitHub GET repos/acme/lib/actions/runs?per_page=100: HTTP 403: boom"
  assert ci.workflows != null
  assert ci_file.read_text()? == before
}

pure github_client() -> github.Client { github.Client(base: forge, token: "") }

test transient_release_errors_retry_and_offline_cache_reuse [fs, net, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  mock_batch(ctx, 502, "{\"message\":\"Bad Gateway\"}", retry_after: true)
  mock_batch(ctx, 503, "{\"message\":\"Unavailable\"}", retry_after: true)
  mock_batch(
    ctx,
    200,
    f"[{{\"tag_name\":\"v1.0.0\",\"target_commitish\":\"{sha_a}\",\"draft\":false,\"prerelease\":false}}]",
  )
  mock_batch(ctx, 200, "{\"status\":\"identical\",\"ahead_by\":0,\"behind_by\":0}")
  let remotes: intent.Object = {"acme/app": {default_branch: "main", sha: sha_b, error: null}}
  let result = env ({XDG_CACHE_HOME: f"{w.cache}"}) {
    remote_status.live_releases(github_client(), ["acme/app"], remotes, true, 10000000000)?
  }?
  let release = result.get("acme/app")?
  assert intent.field(release, "state") is "up-to-date"
  assert intent.field(release, "tag") is "v1.0.0"
  assert intent.field(release, "cached") is false
  let cached = cache.read(cached_file(w.cache, "releases-v2.json")?)
  let offline = remote_status.offline_release(cached, "acme/app", 12000000000)
  assert intent.field(offline, "state") is "up-to-date"
  assert intent.field(offline, "tag") is "v1.0.0"
  assert intent.field(offline, "cached") is true
  assert intent.field(offline, "age_seconds") is 2
}

test a_portable_build_is_not_the_newest_release [fs, net, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  mock_batch(
    ctx,
    200,
    f"[{{\"tag_name\":\"portable-{sha_b}\",\"target_commitish\":\"{sha_b}\",\"draft\":false,\"prerelease\":true}},{{\"tag_name\":\"release-{sha_a}\",\"target_commitish\":\"{sha_a}\",\"draft\":false,\"prerelease\":true}}]",
  )
  mock_batch(ctx, 200, "{\"status\":\"identical\",\"ahead_by\":0,\"behind_by\":0}")
  let remotes: intent.Object = {"acme/app": {default_branch: "main", sha: sha_b, error: null}}
  let result = env ({XDG_CACHE_HOME: f"{w.cache}"}) {
    remote_status.live_releases(github_client(), ["acme/app"], remotes, true, 10000000000)?
  }?
  assert intent.field(result.get("acme/app")?, "tag").require(Str)? == f"release-{sha_a}"
}

test release_error_is_reported_but_prior_cache_survives [fs, net, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  let file = cached_file(w.cache, "releases-v2.json")?
  let before = file.read_text()?
  mock_batch(ctx, 403, "{\"message\":\"boom\"}")
  let remotes: intent.Object = {"acme/lib": {default_branch: "main", sha: sha_b, error: null}}
  let result = env ({XDG_CACHE_HOME: f"{w.cache}"}) {
    remote_status.live_releases(github_client(), ["acme/lib"], remotes, true, 10000000000)?
  }?
  let release = result.get("acme/lib")?
  assert intent.field(release, "state") is "unknown"
  assert intent.field(release, "error") is "GitHub GET repos/acme/lib/releases?per_page=20: HTTP 403: boom"
  assert file.read_text()? == before
  let old = remote_status.offline_release(cache.read(file), "acme/lib", 10000000000)
  assert intent.field(old, "state") is "behind"
  assert intent.field(old, "tag") is "v2.0.0/rc 1"
}

test live_ci_uses_latest_attempt_and_persists_workflows [fs, net, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  let rollup = r"""{"data":{"r0":{"object":{"statusCheckRollup":{"contexts":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-01-01T00:00:00Z","checkSuite":{"databaseId":1,"app":{"name":"GitHub Actions"},"workflowRun":{"databaseId":9,"runAttempt":1,"workflow":{"name":"ci"}}}},{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-01-02T00:00:00Z","checkSuite":{"databaseId":2,"app":{"name":"GitHub Actions"},"workflowRun":{"databaseId":9,"runAttempt":2,"workflow":{"name":"ci"}}}},{"__typename":"StatusContext","context":"deploy","state":"SUCCESS","updatedAt":"2026-01-01T00:00:00Z","creator":{"login":"bot"}},{"__typename":"StatusContext","context":"deploy","state":"FAILURE","updatedAt":"2026-01-02T00:00:00Z","creator":{"login":"bot"}}]}}}}}}"""
  let runs = r"""{"workflow_runs":[{"id":1,"workflow_id":1,"name":"test","path":".github/workflows/test.yml","head_branch":"main","run_number":1,"run_attempt":1,"created_at":"2026-01-01","status":"completed","conclusion":"failure"},{"id":2,"workflow_id":2,"name":"Lint","path":".github/workflows/lint.yml","head_branch":"main","run_number":1,"run_attempt":1,"created_at":"2026-01-01","status":"completed","conclusion":"success"},{"id":3,"workflow_id":3,"name":"ignored","path":".github/workflows/ignored.yml","head_branch":"topic","run_number":1,"run_attempt":1,"created_at":"2026-01-01","status":"completed","conclusion":"failure"}]}"""
  mock_batch(ctx, 200, rollup)
  mock_batch(ctx, 200, runs)
  let remotes: intent.Object = {"acme/lib": {default_branch: "main", sha: sha_b, error: null}}
  let result = env ({XDG_CACHE_HOME: f"{w.cache}"}) {
    remote_status.live_ci(github_client(), ["acme/lib"], set.empty(), remotes, true, 10000000000)?
  }?
  let ci = result.get("acme/lib")?
  assert ci.state == "failed" and ! ci.cached, ci.error ?? "missing error"
  assert ci.sha == sha_b
  assert remote_status.check_state([item for item in ci.checks if item.name == "build"], true) == "passed"
  assert remote_status.check_state([item for item in ci.checks if item.name == "deploy"], true) == "failed"
  assert [item.name for item in ci.workflows ?? []] == ["Lint", "test"]
  assert [item.state for item in ci.workflows ?? []] == ["passed", "failed"]
  let disk = cache.read(cached_file(w.cache, "ci.json")?)
  let saved = remote_status.offline_ci(disk, "acme/lib", false, false, 12000000000)
  assert saved.state == "failed" and saved.cached
  assert saved.age == 2
  assert saved.sha == sha_b
  assert [item.name for item in saved.workflows ?? []] == ["Lint", "test"]
}

pure workflow_run(id: Int, workflow: Int, name: Str, event: Str, conclusion: Str, created: Str) -> intent.Object {
  {
    id,
    workflow_id: workflow,
    name,
    path: f".github/workflows/{name}.yml",
    event,
    head_branch: "main",
    run_number: id,
    run_attempt: 1,
    created_at: created,
    status: "completed",
    conclusion,
  }
}

test live_ci_keeps_a_failed_weekly_workflow_that_newer_runs_push_off_the_page [fs, net, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  let now = claims.epoch("2026-12-27T06:00:00Z")? * 1000000000
  let rollup = r"""{"data":{"r0":{"object":{"statusCheckRollup":null}}}}"""
  let pushed = workflow_run(90, 1, "test", "push", "success", "2026-12-26T20:00:00Z")
  let weekly = workflow_run(3, 2, "weekly", "schedule", "failure", "2026-12-21T12:00:00Z")
  let remotes: intent.Object = {"acme/lib": {default_branch: "main", sha: sha_b, error: null}}
  mock_batch(ctx, 200, rollup)
  mock_batch(ctx, 200, codec.encode("json", {total_count: 1975, workflow_runs: [pushed]})?)
  mock_batch(ctx, 200, codec.encode("json", {total_count: 1, workflow_runs: [weekly]})?)
  let result = env ({XDG_CACHE_HOME: f"{w.cache}"}) {
    remote_status.live_ci(github_client(), ["acme/lib"], set.empty(), remotes, true, now)?
  }?
  let ci = result.get("acme/lib")?
  assert ci.error == null, ci.error ?? ""
  assert [f"{item.name} {item.state}" for item in ci.workflows ?? []] == ["test passed", "weekly failed"]

  # The rest is still reported when the older runs can't be read.
  mock_batch(ctx, 200, rollup)
  mock_batch(ctx, 200, codec.encode("json", {total_count: 1975, workflow_runs: [pushed]})?)
  mock_batch(ctx, 403, "{\"message\":\"boom\"}")
  let refused = env ({XDG_CACHE_HOME: f"{w.cache}"}) {
    remote_status.live_ci(github_client(), ["acme/lib"], set.empty(), remotes, true, now)?
  }?
  let partial = refused.get("acme/lib")?
  let route = "repos/acme/lib/actions/runs?event=schedule&created=%3E%3D2026-12-19T06:00:00Z&per_page=100"
  assert partial.error == f"GitHub GET {route}: HTTP 403: boom", partial.error ?? ""
  assert [f"{item.name} {item.state}" for item in partial.workflows ?? []] == ["test passed"]
}

test live_status_combines_metadata_pulls_and_fresh_cached_results [fs, net, process, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  let future = time.now() / 1000 + 3600
  let ci: intent.Object = {
    "acme/app@head": {
      default_branch: "main",
      sha: sha_b,
      state: "passed",
      checks: [],
      workflow_source: "actions-runs-v4",
      workflows: [],
      fetched_at: future,
    },
  }
  write_cache(cached_file(w.cache, "ci.json")?.parent(), "ci.json", ci)
  let releases: intent.Object = {
    "acme/app@head": {head_sha: sha_b, tag: "v1.0.0", state: "behind", commits_since: 10, fetched_at: future},
  }
  write_cache(cached_file(w.cache, "releases-v2.json")?.parent(), "releases-v2.json", releases)
  let metadata = f"{{\"data\":{{\"r0\":{{\"isArchived\":false,\"isPrivate\":false,\"defaultBranchRef\":{{\"name\":\"main\",\"target\":{{\"oid\":\"{sha_b}\",\"committedDate\":\"2026-01-01T00:00:00Z\"}}}},\"parent\":null}}}}}}"
  let pulls = r"""{"data":{"r0":{"pullRequests":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[{"number":7,"url":"https://example.invalid/pull/7","mergeable":"CONFLICTING","mergeStateStatus":"DIRTY","title":"fix","isDraft":false}]}}}}"""
  mock_batch(ctx, 200, metadata, concurrency: 8)
  mock_batch(ctx, 200, pulls, concurrency: 8)
  let opt = options(repos: ["app"])
  let live: status.Options = {...opt, offline: false}
  let report = env ({
    XDG_CACHE_HOME: f"{w.cache}",
    REPOMOD_ROOT: f"{w.workspace}",
    GITHUB_API_URL: forge,
    GH_ENTERPRISE_TOKEN: "",
    GITHUB_TOKEN: "",
  }) { status.collect(w.data, live)? }?
  assert names(report.rows)? == ["acme/app"]
  let app = report.rows[0]
  assert intent.field(app, "default_branch") is "main"
  assert intent.field(app, "default_sha") == sha_b
  assert intent.field(app, "ci_state") is "passed"
  assert intent.field(app, "ci_cached") is true
  assert intent.field(intent.object_at(app, "release")?, "commits_since") is 10
  let pr = intent.field(app, "open_prs").require(List[intent.Object])?
  assert pr.len() == 1 and intent.field(pr[0], "mergeable") is "CONFLICTING"
  assert status.matches(app, false, true)
}

test cli_details_prints_failing_observations_and_release_errors [fs, net, process, env, time, error] { |ctx|
  let w = world(ctx.temp_root)?
  let result = command(w, ctx, ["--offline", "--repo", "lib", "--details"])?
  assert result.code == 0
  assert "FAIL test" in result.stdout
  assert ! ("PASS Lint" in result.stdout)
  assert "v2.0.0/rc 1 (prerelease) · 12 since" in result.stdout
  assert "acme/lib: test failure https://example.invalid/failure" in result.stderr
  let release: intent.Object = {"acme/lib@head": {state: "unknown", error: "boom", fetched_at: 3}}
  write_cache(cached_file(w.cache, "releases-v2.json")?.parent(), "releases-v2.json", release)
  let failed = command(w, ctx, ["--offline", "--repo", "lib", "--details"])?
  assert failed.code == 0
  assert "release unavailable" in failed.stdout
  assert "acme/lib: release detail: boom" in failed.stderr
}
