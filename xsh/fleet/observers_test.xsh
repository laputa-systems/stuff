use facts
use intent
use observers
use views

const source_fake = r"""
  cli main(port_file: Path, latest: Path) {
    let listener = linux.socket(2, 1)?
    linux.bind(listener, {family: "inet", address: "127.0.0.1", port: 0, scope_id: 0})
    linux.listen(listener)
    port_file.write(f"{linux.getsockname(listener)?.port}")
    while true {
      let fd = linux.accept(listener)?.fd
      let request = unix.read_fd(fd, 65536)?.utf8()?
      let route = request.split(" ")[1]
      let sha = if route.ends_with("=master") { latest.read_text()?.trim() } else { "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" }
      let body = json.encode({sha})?
      let wire = bytes.from_text(f"HTTP/1.1 200 OK\r\nContent-Length: {bytes.from_text(body).len()}\r\nConnection: close\r\n\r\n{body}")
      var sent = 0
      while sent < wire.len() { sent = sent + unix.write_fd(fd, wire[sent..])? }
      unix.close_fd(fd)
    }
  }
  """

const batch_fake = r"""
  proc receive(fd: Int) -> Result[Str] {
    var chunks = []
    while true {
      let chunk = unix.read_fd(fd, 65536)?
      fail "fixture client disconnected" when chunk.is_empty()
      chunks = [@chunks, chunk]
      guard let text = bytes.concat(chunks).utf8() else { continue }
      let parts = text.split("\r\n\r\n")
      continue when parts.len() < 2
      var length = 0
      for line in parts[0].split("\r\n") {
        if line.lower().starts_with("content-length:") { length = line.split(":")[1].trim() as Int }
      }
      let body = parts[1..].join("\r\n\r\n")
      return Ok(text) when bytes.from_text(body).len() >= length
    }
    fail "unreachable"
  }
  cli main(port_file: Path, log: Path) {
    let listener = linux.socket(2, 1)?
    linux.bind(listener, {family: "inet", address: "127.0.0.1", port: 0, scope_id: 0})
    linux.listen(listener)
    port_file.write(f"{linux.getsockname(listener)?.port}")
    while true {
      let fd = linux.accept(listener)?.fd
      let request = receive(fd)?
      let kind = if "pullRequests(states" in request { "pulls" } else { "metadata" }
      let prior = if log.exists() { log.read_text()? } else { "" }
      log.write(prior + kind + "\n")
      let aliases: Map[Str, Any] = {
        [f"r{index}"]: {
          isArchived: false, isPrivate: false,
          defaultBranchRef: {name: "main", target: {oid: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", committedDate: "2026-01-01T00:00:00Z"}}, parent: null,
          pullRequests: {pageInfo: {hasNextPage: index == 0, endCursor: "cursor"}, nodes: []},
        }
        for index in range(20)
      }
      let body = json.encode({data: aliases})?
      let wire = bytes.from_text(f"HTTP/1.1 200 OK\r\nContent-Length: {bytes.from_text(body).len()}\r\nConnection: close\r\n\r\n{body}")
      var sent = 0
      while sent < wire.len() { sent = sent + unix.write_fd(fd, wire[sent..])? }
      unix.close_fd(fd)
    }
  }
  """

test tickets_need_word_boundaries [error] {
  let found = observers.tickets("USR-115 and (STUFF-2), xUSR-1, USR-3x, A_B-1, AB-1-CD-2, _ZZ-4 PR-77.")?
  assert found == ["USR-115", "STUFF-2", "AB-1", "CD-2", "PR-77"]
  assert observers.tickets("no tickets here")?.is_empty()
}

test git_only_projection_does_not_infer_archive_or_deletion [error] {
  let data: intent.Object = {version: 4, repos: {acme: {first: ["tool"], second: ["tool"]}}}
  let raw: intent.Object = {
    views: ["repositories"],
    freshness: "refresh",
    select: {repos: ["acme/first", "acme/second"]},
  }
  let request = views.normalize_snapshot(raw, views.inventory(data)?)?
  let facts: intent.Object = {
    metadata: {"acme/first": {error: "GitHub API access error"}, "acme/second": {error: "GitHub API access error"}},
    git_availability: {"acme/first": {sha: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}},
  }
  let response = views.project(data, intent.intent_revision(data)?, facts, request, "2026-12-11T00:00:00Z")?
  let results = intent.object_at(response, "results")?
  let page = intent.object_at(results, "repositories")?
  let rows = intent.field(page, "items").require(List[intent.Object])?
  assert rows.len() == 2
  assert intent.field(rows[0], "metadata_state") is "git_only"
  assert intent.field(rows[0], "head") is "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  assert intent.field(rows[1], "metadata_state") is "access_error"
  assert intent.field(rows[0], "archived") == null
  assert intent.field(rows[1], "archived") == null
}

test local_agent_observer_matches_only_live_owned_work [fs, process, env, error] { |ctx|
  let workspace = ctx.temp_root / "workspace"
  let directory = workspace / "ctrs"
  directory.mkdir()
  let initialized = run.capture --text git -C $directory init -q
  assert initialized.status.ok
  let remote = run.capture --text git -C $directory remote add origin https://github.com/acme/ctrs.git
  assert remote.status.ok
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let bridge = bin / "pi-subagent-bridge"
  bridge.write(
    "#!/bin/sh\nprintf '%s' '[{\"title\":\"CTRS-200 live\",\"owner_active\":true,\"execution_state\":\"running\"},{\"title\":\"CTRS-201 stale\",\"owner_active\":false,\"execution_state\":\"running\"},{\"title\":\"CTRS-202 finished\",\"owner_active\":true,\"execution_state\":\"succeeded\"}]'\n",
    mode: 0o755,
  )
  let data: intent.Object = {workspace: {root: f"{workspace}", personal_owner: "acme"}}
  let campaigns: Map[Str, intent.Object] = {
    ["200"]: {repositories: ["acme/ctrs"], scope: "CTRS-200"},
    ["201"]: {repositories: ["acme/ctrs"], scope: "CTRS-201"},
    ["202"]: {repositories: ["acme/ctrs"], scope: "CTRS-202"},
    ["other"]: {repositories: ["acme/other"], scope: "CTRS-200"},
  }
  let path = e"PATH" ?? "/usr/bin:/bin"
  let work = env ({PATH: f"{bin}:{path}", REPOMOD_ROOT: f"{workspace}"}) {
    observers.agent_work(data, ["acme/ctrs"], campaigns, 0)?
  }?
  assert work.active == ["200"]
  assert work.errors.is_empty()
}

proc await_port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }

  fail "observer fixture server did not start"
}

test campaign_observations_drive_drift_overlap_and_readiness [fs, net, process, env, time, error] { |ctx|
  guard let probe = linux.socket(2, 1) else { return test.skip("needs Linux sockets") }
  unix.close_fd(probe)
  let file = ctx.temp_root / "source_fake.xsh"
  file.write(source_fake)
  let port_file = ctx.temp_root / "port"
  let latest = ctx.temp_root / "latest"
  latest.write("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
  let server = spawn run ${ctx.xsh_bin} $file $port_file $latest ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let source = "https://github.com/acme/tool/blob/master/docs/roadmap.md"
  let ref = "https://github.com/acme/tool/pull/10"
  let campaign: intent.Object = {
    repositories: ["acme/tool"],
    scope: "Qualify LAP-51",
    objective: "Ship",
    next: "Qualify LAP-51",
    disposition: "active",
    assignment: null,
    plan: source,
    reconciliation: {sources: [{ref: source, revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]},
    evidence: [],
  }
  let campaigns: Map[Str, intent.Object] = {venus: campaign}
  let pulls: Map[Str, List[intent.Object]] = {
    "acme/tool": [
      {
        url: ref,
        title: "LAP-51 qualification",
        draft: true,
      },
      {
        url: f"{ref}1",
        title: "Unrelated launch work",
        draft: false,
      },
    ],
  }
  let matched = observers.campaign_pulls(campaigns, pulls)?
  assert intent.field(matched, "venus").require(List[Str])? == [ref]
  let review = env ({GITHUB_API_URL: f"http://127.0.0.1:{port}", GH_ENTERPRISE_TOKEN: "fixture"}) {
    observers.source_review(campaigns, false)?
  }?
  assert review.errors.is_empty()
  let drift = intent.field(review.drift, "venus").require(List[intent.Object])?
  assert drift.len() == 1
  assert intent.field(drift[0], "ref").require(Str)? == source
  assert intent.field(drift[0], "reviewed") is "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  assert intent.field(drift[0], "observed") is "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  let data: intent.Object = {version: 4, repos: {acme: {tool: ["tool"]}}, campaigns: {venus: campaign}}
  let raw: intent.Object = {
    views: ["brief", "campaigns", "ready", "conflicts"],
    freshness: "refresh",
    select: {repos: ["acme/tool"]},
  }
  let request = views.normalize_snapshot(raw, views.inventory(data)?)?
  let facts: intent.Object = {
    metadata: {"acme/tool": {archived: false}},
    source_drift: review.drift,
    active_agents: ["venus"],
    campaign_prs: matched,
  }
  let response = views.project(data, intent.intent_revision(data)?, facts, request, "2026-12-11T00:00:00Z")?
  let results = intent.object_at(response, "results")?
  let rows = intent.field(intent.object_at(results, "campaigns")?, "items").require(List[intent.Object])?
  assert intent.field(rows[0], "liveness") is "active"
  assert intent.field(rows[0], "overlapping_pull_requests").require(List[Str])? == [ref]
  assert intent.field(intent.object_at(results, "ready")?, "items").require(List[intent.Object])?.is_empty()
  assert intent.field(intent.object_at(results, "conflicts")?, "items").require(List[intent.Object])?.is_empty()
  assert intent.field(intent.object_at(results, "brief")?, "staffed").require(List[Str])? == ["venus"]
  latest.write("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
  let reviewed = env ({GITHUB_API_URL: f"http://127.0.0.1:{port}", GH_ENTERPRISE_TOKEN: "fixture"}) {
    observers.source_review(campaigns, false)?
  }?
  assert reviewed.drift.is_empty()
  let settled: intent.Object = {
    metadata: {"acme/tool": {archived: false}},
    source_drift: reviewed.drift,
    active_agents: [],
    campaign_prs: {},
  }
  let projected = views.project(data, intent.intent_revision(data)?, settled, request, "2026-12-11T00:00:00Z")?
  let settled_results = intent.object_at(projected, "results")?
  let ready = intent.field(intent.object_at(settled_results, "ready")?, "items").require(List[intent.Object])?
  assert ready.len() == 1 and intent.field(ready[0], "id") is "venus"
  assert intent.field(intent.object_at(settled_results, "brief")?, "staffed").require(List[Str])?.is_empty()
}

test collection_shares_metadata_and_reports_partial_pull_coverage [fs, net, process, env, time, error] { |ctx|
  guard let probe = linux.socket(2, 1) else { return test.skip("needs Linux sockets") }
  unix.close_fd(probe)
  let script = ctx.temp_root / "batch_fake.xsh"
  script.write(batch_fake)
  let port_file = ctx.temp_root / "port"
  let log = ctx.temp_root / "calls"
  let server = spawn run ${ctx.xsh_bin} $script $port_file $log ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let workspace = ctx.temp_root / "workspace"
  workspace.mkdir()
  let tools: intent.Object = {[f"tool-{index}"]: ["tool"] for index in range(22)}
  let data: intent.Object = {version: 4, workspace: {root: f"{workspace}", personal_owner: "me"}, repos: {me: tools}}
  let names = [f"me/tool-{index}" for index in range(22)]
  let raw: intent.Object = {
    views: ["brief", "repositories", "status", "ready"],
    freshness: "refresh",
    select: {owners: ["me"], tags: ["tool"], repos: [@names, "ME/TOOL-0"]},
  }
  let request = views.normalize_snapshot(raw, views.inventory(data)?)?
  assert request.repositories.len() == 22
  let observed = env ({
    GITHUB_API_URL: f"http://127.0.0.1:{port}",
    GH_ENTERPRISE_TOKEN: "fixture",
    XDG_CACHE_HOME: f"{ctx.temp_root}/cache",
    REPOMOD_ROOT: f"{workspace}",
  }) {
    facts.collect(data, request, ctx.temp_root, time.now() * 1000000)?
  }?
  assert intent.object_at(observed, "metadata")?.len() == 22
  assert intent.field(observed, "status").require(List[intent.Object])?.len() == 22
  let sources = intent.object_at(observed, "sources")?
  assert intent.field(intent.object_at(sources, "github.metadata")?, "complete") is true
  let pulls = intent.object_at(sources, "open_prs")?
  assert intent.field(pulls, "complete") is false
  let errors = intent.object_at(pulls, "errors")?
  assert ! [row for row in errors if "first 20" in (row.value.require(Str) ?? "")].is_empty()
  let calls = log.read_lines()?
  assert [line for line in calls if line == "metadata"].len() == 2
  assert [line for line in calls if line == "pulls"].len() == 2
}

test the_git_probe_reads_a_forge_through_its_configured_clone_url [fs, net, process, env, time, error] { |ctx|
  let bare = ctx.temp_root / "remote.git"
  let seed = ctx.temp_root / "seed"
  let _ = run.text git init --bare -q --initial-branch=main $bare
  let _ = run.text git init -q --initial-branch=main $seed
  let _ = run.text git -C $seed -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm initial
  let _ = run.text git -C $seed push -q $bare main
  let head = (run.text git -C $seed rev-parse HEAD).trim()
  let workspace = ctx.temp_root / "workspace"
  workspace.mkdir()
  (ctx.temp_root / "config/repomod").mkdir()
  let api = "http://127.0.0.1:1"
  let clone = "ssh://git@127.0.0.1:2222/tool.git"
  (ctx.temp_root / "config/repomod/forge-remotes.toml").write(f"[forge.\"{api}\"]\n\"me/tool\" = [\"{clone}\"]\n")
  let data: intent.Object = {
    version: 4,
    workspace: {root: f"{workspace}", personal_owner: "me"},
    repos: {me: {tool: ["tool"], other: ["tool"]}},
  }
  let raw: intent.Object = {
    views: ["repositories"],
    freshness: "refresh",
    select: {owners: [], tags: [], repos: ["me/tool", "me/other"]},
  }
  let request = views.normalize_snapshot(raw, views.inventory(data)?)?
  let observed = env ({
    GITHUB_API_URL: api,
    XDG_CONFIG_HOME: f"{ctx.temp_root}/config",
    XDG_CACHE_HOME: f"{ctx.temp_root}/cache",
    REPOMOD_ROOT: f"{workspace}",
    GIT_ALLOW_PROTOCOL: "file",
    GIT_CONFIG_COUNT: "1",
    GIT_CONFIG_KEY_0: f"url.file://{bare}.insteadOf",
    GIT_CONFIG_VALUE_0: clone,
  }) {
    facts.collect(data, request, ctx.temp_root, time.now() * 1000000)?
  }?
  let probed = intent.object_at(observed, "git_availability")?
  let tool = intent.object_at(probed, "me/tool")?
  assert intent.field(tool, "default_branch") is "main" and intent.field(tool, "sha") == head
  assert ! ("me/other" in probed)
  let coverage = intent.object_at(intent.object_at(observed, "sources")?, "git.availability")?
  let errors = intent.object_at(coverage, "errors")?
  assert "no clone URL is configured for me/other" in (intent.field(errors, "me/other").require(Str) ?? "")
}
